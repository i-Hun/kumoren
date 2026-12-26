//// Routes of an engine that has claimed a turn. The engine is not trusted: every
//// request carries the token of that turn.
////
//// No transaction is open here: each call of a module ends its own before it
//// returns, so none spans the call of the provider.

import gleam/bool
import gleam/dict
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context} as hub
import hub/handoff
import hub/image_api
import hub/model_choice
import hub/model_record
import hub/observe
import hub/refused_call
import hub/reply
import hub/reply_text
import hub/session_summary
import hub/split_guard
import hub/turn_access
import hub/turn_summary
import identity
import mcp_hub
import models
import sessions
import usage
import wisp.{type Request, type Response}

/// One paid model request. `input` is the JSON text of `messages` and `tools`,
/// `output` the one of `content`, `reasoning`, `tool_calls` and `cut`.
/// With `show_text` the text goes to the events of the turn while the model
/// writes it, if its agent allows it.
pub fn model_call(
  request: Request,
  context: Context,
  turn_id: String,
) -> Response {
  use _ <- turn_access.require_turn(request, context, turn_id)
  use key <- turn_access.require_key(request)
  use body <- wisp.require_json(request)
  use grant <- turn_access.require_running(request, context, turn_id)
  use context <- model_choice.require(context, grant)
  let decoder = {
    use model <- decode.field("model", decode.string)
    case key {
      "summary--" <> _ -> {
        use bytes <- decode.field("tools_bytes", decode.int)
        use fields <- decode.then(decode.dict(decode.string, decode.dynamic))
        case bytes >= 0 && dict.size(fields) == 2 {
          True -> decode.success(#(model, SessionSummary(bytes)))
          False ->
            decode.failure(#(model, SessionSummary(0)), "summary request")
        }
      }
      _ -> {
        use input <- decode.field("input", decode.string)
        use show <- decode.optional_field("show_text", False, decode.bool)
        let visibility = case show {
          True -> Shown
          False -> Hidden
        }
        decode.success(#(model, ModelInput(input, visibility)))
      }
    }
  }
  case decode.run(body, decoder) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(#(model, call)) -> {
      use <- bool.lazy_guard(!identity.allows_model(grant, model), fn() {
        model_record.refused(context.db, grant, "model_not_allowed")
        reply.problem("model_not_allowed", 403)
      })
      let id = turn_id <> "/" <> key
      use provider <- configured(context.provider)
      let route = handoff.route(context, grant)
      case call, key {
        SessionSummary(bytes), _ -> {
          use input, publish <- session_summary.run(context, grant, key, bytes)
          use output, _ <- ask(
            context,
            provider,
            grant,
            id,
            input,
            None,
            route,
            "session",
          )
          publish(output)
        }
        ModelInput(_, _), "handoff-" <> _ ->
          reply.problem("invalid_idempotency_key", 422)
        ModelInput(input, _), "summary-" <> _ -> {
          use attempt, body, scoped, publish <- turn_summary.run(
            context,
            grant,
            key,
            input,
          )
          let kind = case attempt == key {
            True -> "selected"
            False -> "warm"
          }
          use output, _ <- ask(
            context,
            provider,
            grant,
            turn_id <> "/" <> attempt,
            body,
            None,
            scoped,
            kind,
          )
          publish(output)
        }
        ModelInput(input, visibility), _ -> {
          let show = case visibility == Shown && reply_text.may_show(grant) {
            True ->
              Some(fn(request_id, text) {
                reply_text.show(context, grant, request_id, text)
                |> result.replace_error(models.not_shown)
              })
            False -> None
          }
          use output, cost <- ask(
            context,
            provider,
            grant,
            id,
            input,
            show,
            route,
            "",
          )
          reply.ok([#("output", json.string(output)), cost], 200)
        }
      }
    }
  }
}

fn configured(
  provider: Option(models.Provider),
  next: fn(models.Provider) -> Response,
) -> Response {
  case provider {
    None -> reply.problem("provider_not_configured", 503)
    Some(provider) -> next(provider)
  }
}

type Call {
  SessionSummary(tools_bytes: Int)
  ModelInput(input: String, visibility: Visibility)
}

/// Whether the turn wants to show the text while the model writes it.
type Visibility {
  Shown
  Hidden
}

fn ask(
  context: Context,
  provider: models.Provider,
  grant: identity.Grant,
  request_id: String,
  input: String,
  show: Option(fn(String, String) -> Result(Nil, models.NotShown)),
  route: models.Route,
  summary: String,
  respond: fn(String, #(String, json.Json)) -> Response,
) -> Response {
  // The requests of an executor count against the limits of the lead's turn.
  use allowance <- billed(context, grant)
  let selected = case summary {
    "" ->
      model_choice.spare(context, request_id, grant.turn_id, allowance.turn_id)
    _ -> Ok(None)
  }
  let completion = {
    use spare <- result.try(selected)
    models.complete(
      context.meter(grant),
      context.answers,
      provider,
      context.retry,
      context.timer,
      route,
      spare:,
      request_id:,
      turn_id: allowance.turn_id,
      account: hub.account,
      period: hub.period,
      route: grant.model,
      input:,
      image: image_api.of_turn(context, grant.turn_id),
      turn_limit_micro: allowance.limit_micro,
      turn_request_limit: allowance.request_limit,
      show:,
      go_on: fn() { turn_access.still_holds(context, grant) },
    )
  }
  case summary {
    "" -> Nil
    kind -> report(context, allowance.turn_id, request_id, kind)
  }
  case completion {
    Error(refusal) -> refused_call.response(context, grant, refusal)
    // Another model than the allowed one answered: the turn fails (ADR-0030).
    Ok(models.Completion(route:, model:, save_failure:, ..)) if model != route -> {
      context.model_failed(observe.Mismatch, 1)
      case
        sessions.fail_turn(
          context.turns,
          turn_id: grant.turn_id,
          claim_number: grant.claim_number,
          code: "model_mismatch",
        )
      {
        Ok(_) -> reply.problem("model_mismatch", 502)
        Error(refusal) -> reply.refuse(refusal)
      }
      |> refused_call.after_answer(saved: save_failure == None)
    }
    Ok(models.Completion(output:, billing:, save_failure:, retries:, ..)) -> {
      case save_failure {
        None -> Nil
        Some(error) ->
          wisp.log_error("answer not saved: " <> models.answer_error(error))
      }
      case retries {
        [] -> Nil
        _ ->
          wisp.log_warning(
            "model request repeated after: " <> string.join(retries, ", "),
          )
      }
      context.model_failed(observe.Repeated, list.length(retries))
      let settled = case billing {
        models.Charged(_) -> True
        models.Held(..) -> False
      }
      case summary != "" && { save_failure != None || !settled } {
        True -> reply.problem("summary_unsettled", 503)
        False -> respond(output, reply.billed(billing))
      }
      |> refused_call.after_answer(saved: save_failure == None)
    }
  }
}

/// Only settled amounts are costs. A held attempt has no invented price
/// or cache hit. Stable request ids also identify replays in the log.
fn report(ctx: Context, turn: String, id: String, kind: String) -> Nil {
  case usage.attempts(ctx.db, turn, id) {
    Error(_) -> wisp.log_error("summary attempt journal unavailable")
    Ok(attempts) -> {
      let report =
        json.array(attempts, fn(attempt) {
          json.object([
            #("request_id", json.string(attempt.request_id)),
            #("path", json.string(kind)),
            #("latency_ms", json.nullable(attempt.latency_ms, json.int)),
            #(
              "cached_input_tokens",
              json.nullable(attempt.cached_input_tokens, json.int),
            ),
            #("settled_micro", json.nullable(attempt.cost_micro, json.int)),
          ])
        })
      wisp.log_info("compaction " <> json.to_string(report))
    }
  }
}

fn billed(
  context: Context,
  grant: identity.Grant,
  next: fn(split_guard.Allowance) -> Response,
) -> Response {
  case split_guard.allowance(context, grant.session_id, grant.turn_id) {
    Ok(allowance) -> next(allowance)
    Error(split_guard.Unread) -> reply.problem("try_again", 503)
  }
}

/// A repeat reads the same immutable document and records nothing new.
pub fn tool_call(
  request: Request,
  context: Context,
  turn_id: String,
) -> Response {
  use _ <- turn_access.require_turn(request, context, turn_id)
  use _ <- turn_access.require_key(request)
  use body <- wisp.require_json(request)
  use grant <- turn_access.require_running(request, context, turn_id)
  let decoder = {
    use tool <- decode.field("tool", decode.string)
    use document <- decode.field("document", decode.string)
    decode.success(#(tool, document))
  }
  case decode.run(body, decoder) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(#(tool, document)) ->
      case
        mcp_hub.read_document(
          context.documents,
          turn_id:,
          granted_tools: grant.tools,
          tool:,
          document:,
        )
      {
        Error(refusal) -> {
          case refusal {
            mcp_hub.ToolDenied -> turn_access.tool_refused(context, grant)
            mcp_hub.InvalidName
            | mcp_hub.InvalidReport
            | mcp_hub.NameTaken
            | mcp_hub.InvalidTurnId
            | mcp_hub.UnknownDocument
            | mcp_hub.InvalidCitation(_)
            | mcp_hub.TryAgain
            | mcp_hub.Failed(_) -> Nil
          }
          reply.refused_document(refusal)
        }
        Ok(mcp_hub.Document(name:, sha256:, content:)) ->
          reply.ok(
            [
              #("document", json.string(name)),
              #("sha256", json.string(sha256)),
              #("content", json.string(content)),
            ],
            200,
          )
      }
  }
}

/// Drop the lease at a durable step boundary. The signed token alone names
/// the owner: a slow body must not outlive either the token or the claim.
pub fn release(
  request: Request,
  context: Context,
  turn_id: String,
) -> Response {
  use _ <- turn_access.require_turn(request, context, turn_id)
  use key <- turn_access.require_key(request)
  use <- bool.lazy_guard(key != "release", fn() {
    reply.problem("invalid_idempotency_key", 422)
  })
  use body <- wisp.require_json(request)
  use grant <- turn_access.require_turn(request, context, turn_id)
  let empty = dict.new()
  case decode.run(body, decode.dict(decode.string, decode.dynamic)) {
    Ok(fields) if fields == empty ->
      case sessions.release_claim(context.db, turn_id, grant.claim_number) {
        Ok(Nil) -> reply.ok([#("state", json.string("released"))], 200)
        Error(refusal) -> reply.refuse(refusal)
      }
    _ -> reply.problem("invalid_body", 422)
  }
}

/// Keeps the turn with its engine for another lease.
pub fn renew(request: Request, context: Context, turn_id: String) -> Response {
  use grant <- turn_access.require_turn(request, context, turn_id)
  use _ <- turn_access.require_key(request)
  use _ <- turn_access.require_claim(context, grant)
  reply.ok([#("state", json.string("running"))], 200)
}
