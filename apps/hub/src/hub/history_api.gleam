//// The turn journal, steering and the model's working copy.

import gleam/bool
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import history
import hub/context.{type Context}
import hub/context_plan
import hub/history_wire
import hub/model_choice
import hub/replay/input
import hub/reply
import hub/split_guard
import hub/status_line
import hub/turn_access
import hub/working_copy
import identity
import pog
import sessions
import storage
import wisp.{type Request, type Response}

/// Room for what the engine writes around a part of a result.
const part_room = 256

/// A smaller input holds no message and no summary.
const input_tokens_minimum = 8

/// Why nothing was written: the engine lost the turn, or the history refused
/// the events.
pub type NotRecorded {
  ClaimRefused(sessions.Refusal)
  EventRefused(history.Refusal)
}

/// A poll protects the messages it returns until recording or rerouting.
/// It does not extend the lease or acknowledge the messages.
pub fn steering(
  request: Request,
  context: Context,
  turn_id: String,
) -> Response {
  use grant <- turn_access.require_turn(request, context, turn_id)
  use _ <- turn_access.require_key(request)
  use _ <- turn_access.require_person(context, grant)
  use allowance <- allowed(context, grant)
  let read = {
    use tx <- storage.transaction(context.db, on_failure: unavailable)
    use inbox <- result.try(
      sessions.lock_claim(tx, grant.session_id, turn_id, grant.claim_number)
      |> result.map_error(ClaimRefused),
    )
    use messages <- result.try(inbox.pending() |> result.map_error(unavailable))
    use <- bool.guard(messages == [], Ok(messages))
    use pinned <- result.try(
      context_plan.pinned(tx, allowance.turn_id, turn_id)
      |> result.map_error(unavailable),
    )
    use <- bool.guard(pinned, Ok([]))
    inbox.offer() |> result.map_error(unavailable) |> result.replace(messages)
  }
  case read {
    Error(ClaimRefused(reason)) -> reply.refuse(reason)
    Error(EventRefused(reason)) -> refuse(reason)
    Ok(messages) -> {
      let items =
        json.array(messages, fn(message) {
          json.object([
            #("sequence", json.int(message.0)),
            #("text", json.string(message.1)),
          ])
        })
      reply.ok([#("messages", items)], 200)
    }
  }
}

/// Stores all events and takes the corrections among them out of the inbox, or
/// does neither.
pub fn record(request: Request, context: Context, turn_id: String) -> Response {
  use grant <- turn_access.require_turn(request, context, turn_id)
  use key <- turn_access.require_key(request)
  use body <- wisp.require_json(request)
  let decoder = {
    use #(events, corrections) <- decode.then(history_wire.batch_decoder())
    use replay <- decode.optional_field(
      "replay",
      None,
      input.metadata(grant.model, grant.agent, context.reports),
    )
    decode.success(#(events, replay, corrections))
  }
  case decode.run(body, decoder) {
    Error(_) | Ok(#([], _, _)) -> reply.problem("invalid_body", 422)
    Ok(#(events, replay, corrections)) ->
      store(context, grant, key, events, replay, corrections, "recorded")
  }
}

/// The model changes how it sees one result. The history keeps the result.
pub fn edit_result(
  request: Request,
  context: Context,
  turn_id: String,
) -> Response {
  use grant <- turn_access.require_turn(request, context, turn_id)
  use key <- turn_access.require_key(request)
  use body <- wisp.require_json(request)
  case decode.run(body, history_wire.edit_decoder()) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(event) -> store(context, grant, key, [event], None, [], "edited")
  }
}

/// Check the claim, journal the batch and acknowledge corrections atomically.
fn store(
  context: Context,
  grant: identity.Grant,
  request_key: String,
  events: List(history.Event),
  replay: Option(String),
  corrections: List(#(Int, String)),
  done: String,
) -> Response {
  use tx, inbox <- with_claim(context, grant, fn(_) {
    reply.ok([#("state", json.string(done))], 200)
  })
  let turn_id = grant.turn_id
  case events {
    [history.Compacted(history.Summarized(through, text))] if through < 0 -> {
      // Only the paid route can create the receipt. An echo never publishes.
      use saved <- result.try(summary_receipt(tx, turn_id, request_key))
      let sequence = 0 - through
      case saved {
        Some(#(cut, body)) if cut == sequence && body == text -> Ok(Nil)
        Some(_) -> Error(EventRefused(history.RequestKeyReused))
        None -> Error(EventRefused(history.UnsafeCut))
      }
    }
    [history.Compacted(history.Summarized(through, text))] ->
      echo_summary(tx, turn_id, request_key, through, text)
    _ -> {
      use <- bool.guard(
        list.any(events, history_wire.is_summary),
        Error(EventRefused(history.UnsafeCut)),
      )
      use saved <- result.try(
        sessions.find_summary(tx, turn_id, request_key)
        |> result.map_error(unavailable),
      )
      use <- bool.guard(
        saved != None,
        Error(EventRefused(history.RequestKeyReused)),
      )
      use batch <- result.try(
        history.record_batch(tx, turn_id:, request_key:, events:, replay:)
        |> result.map_error(EventRefused),
      )
      use acknowledgement <- result.try(
        inbox.acknowledge(request_key, corrections, case batch {
          history.Written -> sessions.first_write
          history.Replayed -> sessions.repeated_write
        })
        |> result.map_error(unavailable),
      )
      case acknowledgement == sessions.acknowledged {
        True -> Ok(Nil)
        False -> Error(EventRefused(history.RequestKeyReused))
      }
    }
  }
}

fn echo_summary(
  tx: pog.Connection,
  id: String,
  key: String,
  cut: Int,
  text: String,
) -> Result(Nil, NotRecorded) {
  use <- bool.guard(
    key != "summary-" <> int.to_string(cut),
    Error(EventRefused(history.UnsafeCut)),
  )
  use rows <- result.try(
    history.read_reported(tx, id) |> result.map_error(EventRefused),
  )
  case history_wire.has_receipt(rows, cut, text) {
    True -> Ok(Nil)
    False -> Error(EventRefused(history.UnsafeCut))
  }
}

/// The summary that this key has written already. A key that belongs to a batch
/// of events is refused.
pub fn summary_receipt(
  tx: pog.Connection,
  turn_id: String,
  key: String,
) -> Result(Option(#(Int, String)), NotRecorded) {
  use taken <- result.try(
    history.has_batch(tx, turn_id, key) |> result.map_error(unavailable),
  )
  use <- bool.guard(taken, Error(EventRefused(history.RequestKeyReused)))
  sessions.find_summary(tx, turn_id, key) |> result.map_error(unavailable)
}

/// All journal and summary writers take these same locks. `then` runs only
/// after commit, so it can safely make a paid call.
pub fn with_claim(
  context: Context,
  grant: identity.Grant,
  then: fn(a) -> Response,
  work: fn(pog.Connection, sessions.Inbox) -> Result(a, NotRecorded),
) -> Response {
  let written = {
    use tx <- storage.transaction(context.db, on_failure: unavailable)
    use inbox <- result.try(
      sessions.hold_claim(
        tx,
        session_id: grant.session_id,
        turn_id: grant.turn_id,
        claim_number: grant.claim_number,
        lease_seconds: context.claim_seconds,
      )
      |> result.map_error(ClaimRefused),
    )
    work(tx, inbox)
  }
  case written {
    Ok(value) -> then(value)
    Error(ClaimRefused(refusal)) -> reply.refuse(refusal)
    Error(EventRefused(refusal)) -> refuse(refusal)
  }
}

fn unavailable(failure: storage.Failure) -> NotRecorded {
  EventRefused(context_plan.refusal(failure))
}

/// The whole journal, for an engine that takes the turn over.
pub fn read(request: Request, context: Context, turn_id: String) -> Response {
  use events <- events(request, context, turn_id)
  reply.ok([#("entries", history_wire.journal(events))], 200)
}

/// The tool results of the turn without their texts.
pub fn list_results(
  request: Request,
  context: Context,
  turn_id: String,
) -> Response {
  use events <- events(request, context, turn_id)
  reply.ok([#("results", history_wire.results(events))], 200)
}

fn events(
  request: Request,
  context: Context,
  turn_id: String,
  next: fn(List(history.Recorded)) -> Response,
) -> Response {
  use _ <- turn_access.require_key(request)
  use _ <- turn_access.require_running(request, context, turn_id)
  case history.read_history(context.history, turn_id:) {
    Ok(events) -> next(events)
    Error(refusal) -> refuse(refusal)
  }
}

/// Plan the next request after reserving `tools_bytes` for its tools.
pub fn prepare(
  request: Request,
  context: Context,
  turn_id: String,
) -> Response {
  use _ <- turn_access.require_turn(request, context, turn_id)
  use _ <- turn_access.require_key(request)
  use body <- wisp.require_json(request)
  use grant <- turn_access.require_running(request, context, turn_id)
  use context <- model_choice.require(context, grant)
  case decode.run(body, decode.at(["tools_bytes"], decode.int)) {
    Ok(tools_bytes) if tools_bytes >= 0 -> {
      let input_tokens = context.input_tokens - tools_bytes
      use <- bool.lazy_guard(input_tokens < input_tokens_minimum, fn() {
        working_copy.too_large(tools_bytes, context.input_tokens)
      })
      use allowance <- allowed(context, grant)
      planned(context, turn_id, allowance, tools_bytes)
    }
    Ok(_) | Error(_) -> reply.problem("invalid_body", 422)
  }
}

fn allowed(
  context: Context,
  grant: identity.Grant,
  next: fn(split_guard.Allowance) -> Response,
) -> Response {
  case split_guard.allowance(context, grant.session_id, grant.turn_id) {
    Ok(allowance) -> next(allowance)
    Error(split_guard.Unread) -> reply.problem("try_again", 503)
  }
}

fn planned(
  context: Context,
  turn_id: String,
  allowance: split_guard.Allowance,
  tools_bytes: Int,
) -> Response {
  case context_plan.plan_with_limit(context, turn_id, tools_bytes) {
    Ok(#(prepared, limit)) ->
      case status_line.add(context, turn_id, allowance, prepared, limit) {
        Ok(lined) -> working_copy.response(lined)
        Error(failure) -> refuse(context_plan.refusal(failure))
      }
    Error(refusal) -> refuse(refusal)
  }
}

/// One part of a result in full, whatever the working copy shows of it.
pub fn read_result(
  request: Request,
  context: Context,
  turn_id: String,
) -> Response {
  use _ <- turn_access.require_turn(request, context, turn_id)
  use _ <- turn_access.require_key(request)
  use body <- wisp.require_json(request)
  use grant <- turn_access.require_running(request, context, turn_id)
  use context <- model_choice.require(context, grant)
  let decoder = {
    use result <- decode.field("result", decode.int)
    use offset <- decode.field("offset", decode.int)
    decode.success(#(result, offset))
  }
  case decode.run(body, decoder) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(#(result, offset)) -> {
      let bytes = context_plan.result_bytes(context) - part_room
      case
        history.read_result(context.history, turn_id:, result:, offset:, bytes:)
      {
        Error(refusal) -> refuse(refusal)
        Ok(history.Part(content:, next:, total_bytes:)) ->
          reply.ok(
            [
              #("content", json.string(content)),
              #("next", json.nullable(next, json.int)),
              #("total_bytes", json.int(total_bytes)),
            ],
            200,
          )
      }
    }
  }
}

fn refuse(refusal: history.Refusal) -> Response {
  case refusal {
    history.InvalidRequestKey -> reply.problem("invalid_idempotency_key", 422)
    history.InvalidToolCall -> reply.problem("invalid_tool_call", 422)
    history.EmptySummary -> reply.problem("empty_summary", 422)
    history.InvalidNumber -> reply.problem("invalid_number", 422)
    history.EventTooLarge(..) -> reply.problem("event_too_large", 422)
    history.RequestKeyReused -> reply.problem("idempotency_key_reused", 409)
    history.CallsOpen -> reply.problem("calls_open", 409)
    history.UnknownCall -> reply.problem("unknown_call", 409)
    history.CallStartedBefore -> reply.problem("call_started_before", 409)
    history.CallNotStarted -> reply.problem("call_not_started", 409)
    history.UnsafeCut -> reply.problem("unsafe_cut", 409)
    history.UnknownResult -> reply.problem("unknown_result", 404)
    history.TryAgain -> reply.problem("try_again", 503)
    history.Failed(detail:) -> reply.defect("history: " <> detail)
    history.NullCharacter -> reply.problem("null_character", 422)
    // The id comes from a verified token, and no route takes a part of a text.
    history.InvalidTurnId | history.EmptyText ->
      reply.defect("history: " <> string.inspect(refusal))
  }
}
