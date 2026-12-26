//// The tools of the model for MCP servers: find, describe and call, one call or
//// a list of them. The model never gets a list of everything behind the gateway.

import approvals
import gleam/bool
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context, type McpTools, McpTools}
import hub/held_call.{type Allowed, type Call, Call}
import hub/mcp/call_list
import hub/mcp/caller.{type Caller}
import hub/mcp/free_call
import hub/mcp/opened
import hub/mcp/person_key
import hub/mcp/plan_step
import hub/reply
import hub/send_reply
import hub/written_agent
import identity
import mcp_calls
import mcp_hub
import sessions
import wisp.{type Response}

const find_tool = "find_tools"

const describe_tool = "describe_tool"

const no_such_tool = "there is no such tool. Find one with find_tools"

const call_shape =
  "{\"tool\": string, \"arguments\": object}, with numbers of up to 15 digits and no large exponent"

/// The tools of a grant: these only when there is a gateway.
pub fn granted(context: Context, tools: List(String)) -> List(String) {
  case context.mcp {
    Some(_) -> list.append(tools, ours())
    None -> tools
  }
}

/// Who asks, and what they may use now.
type Asker {
  Asker(
    context: Context,
    mcp: McpTools,
    grant: identity.Grant,
    token: String,
    caller: Caller,
    /// The answer goes to a file and not to the model.
    whole: Bool,
  )
}

fn ours() -> List(String) {
  [find_tool, describe_tool, caller.call_tool, caller.call_tools]
}

/// Whether `run` serves the tool of this name.
pub fn is_ours(tool: String) -> Bool {
  list.contains(ours(), tool)
}

/// Runs a call of one of our tools. For an agent that people wrote there are only
/// the tools that it names. `arguments` are the text of the model, or the text of
/// its file for a list of calls.
pub fn run(
  context: Context,
  mcp: McpTools,
  token: String,
  call: Call,
  whole whole: Bool,
) -> Response {
  let grant = call.grant
  let agent =
    written_agent.of(context, grant) |> result.replace_error(mcp_hub.Undecided)
  case agent, caller.of_grant(context, grant) {
    Error(refusal), _ | _, Error(refusal) -> refused(refusal)
    Ok(agent), Ok(who) -> {
      let mcp = case agent {
        None -> mcp
        Some(agent) ->
          McpTools(..mcp, catalog: mcp_hub.only(mcp.catalog, agent.tools))
      }
      let asker = Asker(context:, mcp:, grant:, token:, caller: who, whole:)
      use <- bool.lazy_guard(call.tool == caller.call_tools, fn() {
        use references, next <- call_list.run(context, call)
        all_known(asker, references, next)
      })
      let text = fn(name) {
        json.parse(call.arguments, decode.at([name], decode.string))
      }
      case call.tool == find_tool, call.tool == describe_tool {
        True, _ -> with(text("text"), "{\"text\": string}", find(asker, _))
        _, True -> with(text("tool"), "{\"tool\": string}", describe(asker, _))
        _, _ -> {
          use #(tool, arguments) <- with(
            mcp_calls.read_call(call.arguments),
            call_shape,
          )
          let known = fn(reference, next) {
            known(asker, reference, "not sent: " <> no_such_tool, next)
          }
          use <- plan_step.run(context, call, known, call_once(asker, _))
          call_once(asker, Call(..call, tool:, arguments:))
        }
      }
    }
  }
}

/// The model hears what a call has to look like.
fn with(
  value: Result(a, error),
  shape: String,
  next: fn(a) -> Response,
) -> Response {
  case value {
    Ok(value) -> next(value)
    Error(_) -> send_reply.done("not done: the arguments must be " <> shape)
  }
}

fn refused(refusal: mcp_hub.CallerRefusal) -> Response {
  case refusal {
    mcp_hub.NotSignedIn -> reply.problem("unauthorized", 401)
    mcp_hub.TurnOver -> reply.refuse(sessions.ClaimLost)
    mcp_hub.Undecided -> reply.problem("try_again", 503)
    mcp_hub.Broken(detail:) -> reply.defect("mcp caller: " <> detail)
  }
}

/// The best few tools for some words, without their arguments.
fn find(asker: Asker, text: String) -> Response {
  let report = fn(problem) { wisp.log_error("mcp catalog: " <> problem) }
  let caller.Caller(person:, scopes:) = asker.caller
  case
    mcp_hub.find_tools(
      asker.mcp.catalog,
      asker.mcp.keys,
      scopes:,
      person:,
      text:,
      report:,
    )
  {
    Error(refusal) -> unavailable(refusal)
    Ok([]) -> send_reply.done("no tool fits. Try other words, in English too")
    Ok(tools) ->
      list.map(tools, fn(tool) {
        tool.reference
        <> about(tool.mode)
        <> connection(tool.not_connected)
        <> ": "
        <> tool.description
      })
      |> string.join("\n")
      |> send_reply.done
  }
}

fn about(mode: mcp_hub.Mode) -> String {
  case mcp_hub.asks(mode) {
    True -> " (a person has to allow each call)"
    False -> ""
  }
}

fn alone(mode: mcp_hub.Mode) -> String {
  case mode == mcp_hub.ask_alone {
    True -> " (in call_tools, a file with it may hold no other tool)"
    False -> ""
  }
}

fn connection(not_connected: Option(String)) -> String {
  case not_connected {
    None -> ""
    Some(server) -> " (works after " <> person_key.connect(server) <> ")"
  }
}

/// One tool with the schema of its arguments.
fn describe(asker: Asker, reference: String) -> Response {
  use tool <- known(asker, reference, no_such_tool)
  send_reply.done(
    reference
    <> about(tool.mode)
    <> alone(tool.mode)
    <> ": "
    <> tool.description
    <> opened.rule(tool)
    <> "\nJSON schema of the arguments: "
    <> tool.input_schema,
  )
}

fn known(
  asker: Asker,
  reference: String,
  missing: String,
  next: fn(mcp_hub.Tool) -> Response,
) -> Response {
  let scopes = asker.caller.scopes
  case mcp_hub.describe_tool(asker.mcp.catalog, scopes:, reference:) {
    Ok(tool) -> next(tool)
    Error(refusal) if refusal == mcp_hub.NoSuchTool -> send_reply.done(missing)
    Error(refusal) -> unavailable(refusal)
  }
}

fn unavailable(refusal: mcp_hub.CatalogRefusal) -> Response {
  case refusal == mcp_hub.CatalogUnavailable {
    True -> reply.problem("try_again", 503)
    False -> reply.defect("mcp catalog: " <> string.inspect(refusal))
  }
}

/// The tools of a list by their names. All of them have to exist.
fn all_known(
  asker: Asker,
  references: List(String),
  next: fn(List(#(String, mcp_hub.Tool))) -> Response,
) -> Response {
  case references {
    [] -> next([])
    [reference, ..rest] -> {
      let missing = "not done: " <> reference <> ": " <> no_such_tool
      use tool <- known(asker, reference, missing)
      use key <- person_key.with(asker.mcp.keys, tool, asker.caller.person)
      use <- without_key(key)
      use others <- all_known(asker, rest)
      next([#(reference, tool), ..others])
    }
  }
}

/// Nobody is asked about a list with a call that cannot go out.
fn without_key(
  key: Result(value, person_key.NoKey),
  next: fn() -> Response,
) -> Response {
  case key {
    Ok(_) -> next()
    Error(why) -> send_reply.done(person_key.no_key_to_string(why))
  }
}

/// Sends a call through the gateway, at most once. The same `call_id` again
/// gives what became of the first one.
fn call_once(asker: Asker, call: Call) -> Response {
  let context = asker.context
  // What became of the call counts also when the tool is gone, and a person who
  // was asked decides also when the tool asks no more.
  use asked <- held_call.asked(context, call)
  use <- held_call.recorded(context, call)
  use <- free_call.recorded(context, call)
  use about <- known(asker, call.tool, "not sent: " <> no_such_tool)
  use key <- person_key.with(asker.mcp.keys, about, asker.caller.person)
  let view = held_call.view(call.arguments)
  let was_asked = asked == held_call.Asked
  let needs_yes = was_asked || mcp_hub.asks(about.mode)
  case key {
    Ok(key) if needs_yes -> {
      use allowed <- held_call.run(context, call, view:)
      let outcome = send(asker, about, key, call)
      opened.shown(context, call, about, outcome)
      settle(context, call, allowed, outcome)
    }
    Ok(key) -> {
      use address <- opened.checked(context, call, about)
      use <- free_call.run(context, call, address:, limit: about.turn_limit)
      send(asker, about, key, call)
    }
    // A yes may be there already, and no later call may use it.
    Error(why) if was_asked -> {
      use allowed <- held_call.run(context, call, view:)
      use <- unsent(context, call, allowed, person_key.no_key_to_string(why))
      held_call.recorded(context, call, used_without_record)
    }
    // Nobody is asked about a call that cannot go out.
    Error(why) -> send_reply.done(person_key.no_key_to_string(why))
  }
}

fn send(
  asker: Asker,
  tool: mcp_hub.Tool,
  key: Option(#(String, String)),
  call: Call,
) -> mcp_calls.Outcome {
  mcp_calls.call_tool(
    asker.mcp.gateway,
    token: asker.token,
    call_id: call.id,
    server: tool.server,
    tool: tool.name,
    protocol: tool.protocol,
    key:,
    arguments: call.arguments,
    output: tool.output,
    whole: asker.whole,
  )
}

/// The record says whether the call was sent: the hub writes it before its yes
/// to the gateway. When it does not, the yes is used up now, so a late question
/// of the gateway gets a no.
fn settle(
  context: Context,
  call: Call,
  allowed: Allowed,
  outcome: mcp_calls.Outcome,
) -> Response {
  let finish = held_call.finish(context, call, allowed, _)
  let unsent = fn(text, otherwise) {
    unsent(context, call, allowed, text, otherwise)
  }
  case outcome {
    mcp_calls.Answered(text:) -> finish(Some(text))
    mcp_calls.Rejected(status:) -> finish(Some(send_reply.rejected(status)))
    mcp_calls.Failed -> {
      use <- unsent("not sent: the gateway failed")
      finish(None)
    }
    mcp_calls.NoAnswer -> {
      use <- unsent("not sent: the gateway gave no clear answer")
      finish(None)
    }
    // The same call was sent twice to us, and the other one got the yes.
    mcp_calls.Refused(code:) -> {
      use <- unsent("not sent: the hub refused it: " <> code)
      held_call.recorded(context, call, used_without_record)
    }
  }
}

/// Uses up the yes of a call that was not sent. `otherwise` answers when it is
/// used already.
fn unsent(
  context: Context,
  call: Call,
  allowed: Allowed,
  text: String,
  otherwise: fn() -> Response,
) -> Response {
  case held_call.close(context, call, allowed, text) {
    Ok(Nil) -> send_reply.done(text)
    Error(refusal) if refusal == approvals.AlreadyUsed -> otherwise()
    Error(refusal) ->
      held_call.not_begun(context, call, held_call.Stored(refusal))
  }
}

fn used_without_record() -> Response {
  reply.defect("a used yes without a send record")
}
