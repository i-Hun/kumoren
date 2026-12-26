//// The engine routes of the tools that reach the outside (ADR-0051): a call that
//// a person may have to allow first, and a turn that waits for them.

import approvals
import delegation
import gleam/bool
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/answer
import hub/autonomy
import hub/context.{type Context}
import hub/gateway.{type Gateway}
import hub/held_call.{type Allowed, type Call, Call}
import hub/image_tool
import hub/mcp/approval
import hub/mcp/free_call
import hub/mcp/tools_api
import hub/memory_tools
import hub/named_approvers
import hub/question_api
import hub/reply
import hub/schedule_tool
import hub/send_record
import hub/send_reply
import hub/split_task
import hub/turn_access
import hub/wake_tool
import hub/webhook/report
import hub/wiki_tools
import identity
import mcp_calls
import mcp_hub
import mcp_plans
import model_media
import questions
import sessions
import storage
import wisp.{type Request, type Response}

/// The model calls the tool by this name.
pub const tool = "send"

const arguments_text =
  "not sent: the arguments must be an object with the string \"text\" alone"

/// The tools of a grant: `send` only when there is a receiver.
pub fn granted(context: Context, tools: List(String)) -> List(String) {
  let tools =
    tools_api.granted(context, list.append(tools, [question_api.tool]))
  let tools = case context.media.drawer {
    Some(_) -> list.append(tools, [image_tool.tool])
    None -> tools
  }
  case context.send {
    Some(_) -> list.append(tools, [tool])
    None -> tools
  }
}

/// The answer is what the model reads, whether the call was sent, waits or was
/// refused.
pub fn handle(request: Request, context: Context, turn_id: String) -> Response {
  use _ <- turn_access.require_turn(request, context, turn_id)
  use _ <- turn_access.require_key(request)
  use body <- wisp.require_json(request)
  use grant <- turn_access.require_turn(request, context, turn_id)
  let decoder = {
    use call_id <- decode.field("call_id", decode.string)
    use name <- decode.field("tool", decode.string)
    use arguments <- decode.field("arguments", decode.string)
    // An engine from before lists of calls does not say.
    use whole <- decode.optional_field("whole", False, decode.bool)
    decode.success(#(call_id, name, arguments, whole))
  }
  case decode.run(body, decoder) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(#(call_id, name, arguments, whole)) -> {
      use <- bool.guard(
        !held_call.valid_id(call_id),
        reply.problem("invalid_body", 422),
      )
      let granted = list.contains(grant.tools, name)
      let call = Call(grant:, id: call_id, tool: name, arguments:)
      use <- turn_access.require_open_split(context, grant)
      let memory = case memory_tools.is_ours(name) {
        True -> context.memory_engine
        False -> None
      }
      let drawer = case name == image_tool.tool && granted {
        True -> context.media.drawer
        False -> None
      }
      use <- with_drawer(context, drawer, call)
      case context.send, context.mcp, memory {
        Some(gateway), _, _ if granted && name == tool -> {
          use <- holding(context, grant)
          run(context, gateway, call)
        }
        _, _, Some(engine) if granted -> memory_tools.run(context, engine, call)
        _, _, _
          if granted
          && { name == wiki_tools.search_tool || name == wiki_tools.read_tool }
        -> wiki_tools.run(context, call)
        _, _, _ if granted && name == question_api.tool -> {
          use <- holding(context, grant)
          use _ <- held_call.may_work(context, grant)
          question_api.ask(context, call)
        }
        _, _, _ if granted && name == schedule_tool.tool -> {
          use <- holding(context, grant)
          use _ <- held_call.may_work(context, grant)
          schedule_tool.run(context, call)
        }
        _, _, _ if granted && name == wake_tool.tool -> {
          use <- holding(context, grant)
          use _ <- held_call.may_work(context, grant)
          wake_tool.run(context, call)
        }
        _, _, _ if granted && name == split_task.tool -> {
          use <- holding(context, grant)
          use _ <- held_call.may_work(context, grant)
          split_task.run(context, call)
        }
        _, Some(mcp), _ if granted -> {
          use <- bool.lazy_guard(!tools_api.is_ours(name), fn() {
            denied(context, grant)
          })
          use <- holding(context, grant)
          let token = reply.bearer(request) |> option.unwrap("")
          tools_api.run(context, mcp, token, call, whole:)
        }
        _, _, _ -> denied(context, grant)
      }
    }
  }
}

/// Runs a call of `generate_image`, and leaves any other to the caller.
fn with_drawer(
  context: Context,
  drawer: Option(model_media.Drawer),
  call: Call,
  otherwise: fn() -> Response,
) -> Response {
  case drawer {
    None -> otherwise()
    Some(drawer) -> {
      use <- holding(context, call.grant)
      use _ <- held_call.may_work(context, call.grant)
      image_tool.run(context, drawer, call)
    }
  }
}

fn denied(context: Context, grant: identity.Grant) -> Response {
  turn_access.tool_refused(context, grant)
  reply.problem("tool_denied", 403)
}

/// Stores the deadline of the open question, or the next look of a plan
/// (ADR-0070), if there still is one, and ends the claim.
pub fn wait(request: Request, context: Context, turn_id: String) -> Response {
  use grant <- turn_access.require_turn(request, context, turn_id)
  use _ <- turn_access.require_key(request)
  let done = {
    use tx <- storage.transaction(context.db, fn(failure) {
      held_call.Stored(send_record.unavailable(failure))
    })
    // The session and the turn are locked before the question is read.
    use _ <- result.try(
      sessions.lock_claim(tx, grant.session_id, turn_id, grant.claim_number)
      |> result.map_error(held_call.Claim),
    )
    use asks <- result.try(
      approvals.open_question(tx, turn_id) |> result.map_error(held_call.Stored),
    )
    use question <- result.try(
      questions.open(tx, turn_id)
      |> result.map_error(fn(failure) {
        held_call.Stored(send_record.unavailable(failure))
      }),
    )
    use parts <- result.try(
      delegation.open_deadline(tx, turn_id)
      |> result.map_error(fn(failure) {
        held_call.Stored(send_record.unavailable(failure))
      }),
    )
    use look <- result.try(
      mcp_plans.next_look(tx, turn_id)
      |> result.map_error(fn(_) { held_call.Claim(sessions.TryAgain) }),
    )
    // A question to a person comes first, then the next look at slow work; the
    // parts of a split wait behind both.
    let answer_until =
      option.map(asks, fn(asks) { asks.expires_at })
      |> option.or(option.map(question, fn(question) { question.expires_at }))
    let until = answer_until |> option.or(look) |> option.or(parts)
    use Nil <- result.try(
      sessions.wait_claim(tx, turn_id, grant.claim_number, until)
      |> result.map_error(held_call.Claim),
    )
    // A plan that looks again and the parts of a split wait for no person.
    case answer_until, context.webhooks {
      Some(_), Some(_) ->
        report.waits(tx, grant.session_id, turn_id)
        |> result.map_error(fn(failure) {
          held_call.Stored(send_record.unavailable(failure))
        })
      Some(_), None | None, _ -> Ok(Nil)
    }
  }
  case done {
    Ok(Nil) -> reply.ok([#("state", json.string("released"))], 200)
    Error(failure) -> held_call.failed(failure)
  }
}

/// Keeps the turn with its engine; the right to act is asked where it matters.
fn holding(
  context: Context,
  grant: identity.Grant,
  next: fn() -> Response,
) -> Response {
  case
    sessions.renew_claim(
      context.turns,
      turn_id: grant.turn_id,
      claim_number: grant.claim_number,
      lease_seconds: context.claim_seconds,
    )
  {
    Ok(Nil) -> next()
    Error(refusal) -> reply.refuse(refusal)
  }
}

fn run(context: Context, gateway: Gateway, call: Call) -> Response {
  case answer.personal(call.arguments) {
    Error(_) -> send_reply.done(arguments_text)
    Ok(text) -> {
      // What became of the call counts also when the level has changed since, and a
      // person who was asked decides also when nobody would be asked now.
      use <- held_call.recorded(context, call)
      use <- free_call.recorded(context, call)
      use question <- held_call.asked(context, call)
      use ruled <- ruled(context, call.tool)
      let asks =
        question == held_call.Asked
        || ruled
        || autonomy.asks(context.autonomy, undo: autonomy.CannotBeTakenBack)
      use <- bool.lazy_guard(!asks, fn() {
        send_freely(context, gateway, call, text)
      })
      use allowed <- held_call.run(context, call, view: held_call.view(text))
      send_once(context, gateway, call, text, allowed)
    }
  }
}

/// Whether a rule names who allows this tool (ADR-0113).
fn ruled(
  context: Context,
  tool: String,
  next: fn(Bool) -> Response,
) -> Response {
  case named_approvers.ruled(context, tool) {
    Ok(ruled) -> next(ruled)
    Error(refusal) -> held_call.failed(held_call.Stored(refusal))
  }
}

/// Only after the commit the receiver is called, once.
fn send_once(
  context: Context,
  gateway: Gateway,
  call: Call,
  text: String,
  allowed: Allowed,
) -> Response {
  case held_call.begin(context, call, allowed) {
    Error(failure) -> held_call.not_begun(context, call, failure)
    Ok(Nil) ->
      post(gateway, allowed.request_id, text)
      |> option.from_result
      |> held_call.finish(context, call, allowed, _)
  }
}

/// The same without a question. The record comes first here too.
fn send_freely(
  context: Context,
  gateway: Gateway,
  call: Call,
  text: String,
) -> Response {
  use _ <- held_call.may_work(context, call.grant)
  use <- free_call.run(context, call, address: None, limit: None)
  case approval.free(context, call) {
    Ok(approval) if approval == mcp_hub.approved -> {
      let id = send_record.request_id(call.grant.turn_id, call.id)
      case post(gateway, id, text) {
        Ok(text) -> mcp_calls.Answered(text:)
        Error(_) -> mcp_calls.NoAnswer
      }
    }
    Ok(_) -> mcp_calls.Refused(code: "already_sent")
    Error(_) -> mcp_calls.Refused(code: "undecided")
  }
}

fn post(
  receiver: Gateway,
  id: String,
  text: String,
) -> Result(String, gateway.SendError) {
  json.object([
    #("tool", json.string(tool)),
    #("arguments", json.object([#("text", json.string(text))])),
    #("send_id", json.string(id)),
  ])
  |> json.to_string
  |> receiver
}
