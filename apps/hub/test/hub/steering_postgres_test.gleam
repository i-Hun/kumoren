//// HTTP against a real inbox and journal. A read is not a delivery receipt.

import audit
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import history
import hub/context.{type Context, Context}
import hub/history_wire
import hub/support.{type Turn, Turn}
import identity
import models
import sessions
import usage

fn correct(
  ctx: Context,
  session: String,
  key: String,
  text: String,
) -> #(Int, String) {
  support.send(
    ctx,
    support.post(
      "/api/v1/sessions/" <> session <> "/messages",
      support.access_token,
      key,
      [#("text", json.string(text))],
    ),
  )
}

fn pending(ctx: Context, turn: Turn) -> List(#(Int, String)) {
  let assert #(200, body) =
    support.call(ctx, turn, turn.token, "steering", "steering", [])
  let item = {
    use sequence <- decode.field("sequence", decode.int)
    use text <- decode.field("text", decode.string)
    decode.success(#(sequence, text))
  }
  let assert Ok(messages) =
    json.parse(body, decode.at(["messages"], decode.list(item)))
  messages
}

fn correction(sequence: Int, text: String) -> json.Json {
  json.object([
    #("kind", json.string("user")),
    #("sequence", json.int(sequence)),
    #("text", json.string(text)),
  ])
}

fn record(
  ctx: Context,
  turn: Turn,
  key: String,
  events: List(json.Json),
) -> #(Int, String) {
  support.call(ctx, turn, turn.token, "events", key, [
    #("events", json.preprocessed_array(events)),
  ])
}

fn journal(ctx: Context, turn: Turn) -> List(history.Event) {
  let assert #(200, body) =
    support.call(ctx, turn, turn.token, "history", "history", [])
  let events = decode.list(history_wire.event_decoder())
  let assert Ok(entries) = json.parse(body, decode.at(["entries"], events))
  entries
}

pub fn killed_reader_expiry_foreign_token_and_reclaim_test() -> Nil {
  use database <- support.with_database
  let ctx = support.hub(database, None)
  support.drain(ctx)
  let other = support.claimed(ctx, support.fresh("other"))
  let id = support.fresh("session")
  let short = Context(..ctx, claim_seconds: 1)
  let turn = support.claimed(short, id)
  assert correct(ctx, id, "edit", "use B").0 == 202
  let seen = process.new_subject()
  let reader =
    process.spawn_unlinked(fn() {
      process.send(seen, pending(short, turn))
      process.receive_forever(process.new_subject())
    })
  assert process.receive(seen, within: 2000) == Ok([#(2, "use B")])
  process.kill(reader)
  assert support.call(ctx, turn, other.token, "steering", "read", []).0 == 403
  assert pending(ctx, other) == []
  let batch = [correction(2, "use B")]
  assert record(ctx, other, "wrong", batch).0 == 409
  assert journal(ctx, other) == []
  process.sleep(1100)
  let lost = #(409, "{\"error\":\"claim_lost\"}")
  assert support.call(ctx, turn, turn.token, "steering", "read", []) == lost
  assert record(ctx, turn, "retry", batch) == lost
  let #(key, body) = support.claim_until(ctx, "Compare " <> id, 1000)
  let next =
    Turn(support.text_of(body, "turn_id"), support.text_of(body, "token"), key)
  assert next.id == turn.id
  assert support.call(ctx, turn, turn.token, "steering", "read", []) == lost
  assert record(ctx, turn, "retry", batch) == lost
  assert pending(ctx, next) == [#(2, "use B")]
  assert journal(ctx, next) == []
  assert record(ctx, next, "retry", batch).0 == 200
  assert record(ctx, next, "retry", batch).0 == 200
  assert record(ctx, next, "different", batch).0 == 409
  assert pending(ctx, next) == []
  assert journal(ctx, next) == [history.Said(history.User("use B"))]
}

pub fn reclaim_replays_a_paid_reply_before_changing_its_input_test() -> Nil {
  let sends = process.new_subject()
  let provider = support.provider(sends, support.model, fn() { Nil })
  use database <- support.with_database
  let ctx = support.hub(database, Some(provider))
  support.drain(ctx)
  let short = Context(..ctx, claim_seconds: 1)
  let id = support.fresh("session")
  let turn = support.claimed(short, id)
  let model = support.model_body(support.model)
  let assert #(200, paid) =
    support.call(short, turn, turn.token, "model-calls", "model-1", model)
  assert correct(ctx, id, "edit", "new input").0 == 202
  // The engine died after paying but before recording the reply. Changing
  // model-1's input now would conflict with the saved request digest.
  process.sleep(1100)
  let #(key, body) = support.claim_until(ctx, "Compare " <> id, 1000)
  let next =
    Turn(support.text_of(body, "turn_id"), support.text_of(body, "token"), key)
  assert next.id == turn.id
  assert pending(ctx, next) == []
  assert support.call(ctx, next, next.token, "model-calls", "model-1", model)
    == #(200, paid)
  assert support.count(sends) == 1
  let reply = history.ModelReply(support.text_of(paid, "output"), "", [])
  assert support.call(ctx, next, next.token, "events", "reply", [
      #("events", history_wire.messages([reply])),
    ]).0
    == 200
  assert pending(ctx, next) == [#(2, "new input")]
  assert record(ctx, next, "edit", [correction(2, "new input")]).0 == 200
  assert journal(ctx, next)
    == [history.Said(reply), history.Said(history.User("new input"))]
}

fn reclaim(ctx: Context, id: String, turn: Turn) -> Turn {
  process.sleep(1100)
  let #(key, body) = support.claim_until(ctx, "Compare " <> id, 1000)
  assert support.text_of(body, "turn_id") == turn.id
  Turn(turn.id, support.text_of(body, "token"), key)
}

/// The provider cannot return until the replacement has polled and retried.
pub fn reclaim_keeps_the_input_of_an_in_flight_request_test() -> Nil {
  let sends = process.new_subject()
  let entered = process.new_subject()
  let done = process.new_subject()
  let provider =
    support.provider(sends, support.model, fn() {
      let release = process.new_subject()
      process.send(entered, release)
      let assert Ok(Nil) = process.receive(release, within: 10_000)
      Nil
    })
  use database <- support.with_database
  let ctx = support.hub(database, Some(provider))
  support.drain(ctx)
  let short = Context(..ctx, claim_seconds: 1)
  let id = support.fresh("session")
  let a = support.claimed(short, id)
  let model = support.model_body(support.model)
  let ask = fn(ctx, turn: Turn) {
    support.call(ctx, turn, turn.token, "model-calls", "model-1", model)
  }
  process.spawn(fn() { process.send(done, ask(short, a)) })
  let assert Ok(release) = process.receive(entered, within: 5000)
  assert correct(ctx, id, "edit", "new input").0 == 202
  let b = reclaim(ctx, id, a)
  assert pending(ctx, b) == []
  assert ask(ctx, b) == #(409, "{\"error\":\"already_requested\"}")
  let assert Ok([_, unread]) = sessions.read_session(ctx.turns, id)
  assert unread.correction == Some(sessions.Unread) && unread.waiting
  process.send(release, Nil)
  let assert Ok(#(200, paid)) = process.receive(done, within: 5000)
  assert pending(ctx, b) == []
  assert ask(ctx, b) == #(200, paid)
  assert support.count(sends) == 1
  assert ctx.turn_costs([b.id]) == Ok([#(b.id, usage.TurnCost(120, 0))])
  let reply = history.ModelReply(support.text_of(paid, "output"), "", [])
  assert support.call(ctx, b, b.token, "events", "reply", [
      #("events", history_wire.messages([reply])),
    ]).0
    == 200
  assert pending(ctx, b) == [#(2, "new input")]
  let edit = [correction(2, "new input")]
  assert record(ctx, b, "edit", edit).0 == 200
  assert record(ctx, b, "edit", edit).0 == 200
  assert record(ctx, b, "another", edit).0 == 409
  assert pending(ctx, b) == []
  assert journal(ctx, b)
    == [history.Said(reply), history.Said(history.User("new input"))]
}

pub fn a_reclaimed_request_cannot_reserve_after_the_new_engine_polls_test() -> Nil {
  let sends = process.new_subject()
  let provider = support.provider(sends, support.model, fn() { Nil })
  use database <- support.with_database
  let ctx = support.hub(database, Some(provider))
  support.drain(ctx)
  let id = support.fresh("session")
  let short = Context(..ctx, claim_seconds: 1)
  let a = support.claimed(short, id)
  let replacement = process.new_subject()
  // The route has accepted the claim, but has not reserved anything yet.
  let stalled =
    Context(..short, meter: fn(grant) {
      assert correct(ctx, id, "edit", "updated").0 == 202
      let b = reclaim(ctx, id, a)
      assert pending(ctx, b) == [#(2, "updated")]
      assert record(ctx, b, "edit", [correction(2, "updated")]).0 == 200
      process.send(replacement, b)
      ctx.meter(grant)
    })
  let model = support.model_body(support.model)
  assert support.call(stalled, a, a.token, "model-calls", "model-1", model)
    == #(409, "{\"error\":\"claim_lost\"}")
  let assert Ok(b) = process.receive(replacement, within: 0)
  assert usage.has_reservation(ctx.db, b.id <> "/model-1") == Ok(False)
  assert support.count(sends) == 0
  let changed =
    support.model_body_with(
      support.model,
      "{\"messages\":[{\"role\":\"user\",\"content\":\"updated\"}]}",
    )
  assert support.call(ctx, b, b.token, "model-calls", "model-1", changed).0
    == 200
  assert support.count(sends) == 1
  assert journal(ctx, b) == [history.Said(history.User("updated"))]
}

fn meter(ctx: Context, turn: Turn) -> models.Meter {
  let assert Ok(grant) =
    identity.verify_turn_token(
      ctx.turn_key,
      ctx.clock,
      token: turn.token,
      turn_id: turn.id,
    )
  ctx.meter(grant)
}

fn reserve(
  ctx: Context,
  turn: Turn,
  key: String,
) -> Result(usage.Outcome, usage.Refusal) {
  usage.reserve(
    usage.postgres(ctx.db),
    request_id: key,
    turn_id: turn.id,
    account: context.account,
    period: context.period,
    route: support.model,
    request_digest: "digest",
    price_version: "test-1",
    maximum_micro: 100,
    turn_limit_micro: ctx.turn_limit_micro,
    turn_request_limit: ctx.turn_request_limit,
    shares: [],
  )
}

pub fn an_unsent_reservation_already_pins_the_input_test() -> Nil {
  use database <- support.with_database
  let ctx = support.hub(database, None)
  support.drain(ctx)
  let id = support.fresh("session")
  let a = support.claimed(Context(..ctx, claim_seconds: 1), id)
  let old = meter(ctx, a)
  let key = a.id <> "/model-1"
  assert reserve(ctx, a, key) == Ok(usage.Done)
  assert correct(ctx, id, "edit", "wait").0 == 202
  let b = reclaim(ctx, id, a)
  assert pending(ctx, b) == []
  let assert Ok([_, unread]) = sessions.read_session(ctx.turns, id)
  assert unread.correction == Some(sessions.Unread)
  assert journal(ctx, b) == []
  assert old.mark_sent(key) == Error(models.admission_denied("claim_lost"))
  // Nothing went out under the id, so its money is back. The new owner sends
  // under the next one.
  assert usage.release(usage.postgres(ctx.db), request_id: key)
    == Ok(usage.Repeated)
  assert reserve(ctx, b, key <> "/2") == Ok(usage.Done)
  let current = meter(ctx, b)
  assert current.mark_sent(key <> "/2") == Ok(Nil)
  assert pending(ctx, b) == []
}

/// Nothing was sent, so the money of the reservation returns at once. The turn
/// has its final event by then, and the journal takes the return after it.
pub fn a_stopped_turn_returns_what_it_did_not_send_test() -> Nil {
  use database <- support.with_database
  let ctx = support.hub(database, None)
  support.drain(ctx)
  use finished <- list.each([False, True])
  let session = support.fresh("session")
  let turn = support.claimed(ctx, session)
  let old = meter(ctx, turn)
  let key = turn.id <> "/model-1"
  let store = usage.postgres(ctx.db)
  assert reserve(ctx, turn, key) == Ok(usage.Done)
  let assert Ok(_) =
    sessions.stop_turn(ctx.turns, session_id: session, turn_id: turn.id)
  case finished {
    True -> {
      let assert #(200, _) =
        support.call(ctx, turn, turn.token, "stopped", "stopped", [])
      Nil
    }
    False -> Nil
  }
  assert old.mark_sent(key) == Error(models.admission_denied("turn_stopped"))
  assert usage.release(store, request_id: key) == Ok(usage.Repeated)
  // After the final event it is in the late series.
  let read = case finished {
    True -> audit.late_events
    False -> audit.events
  }
  let assert Ok(events) = read(ctx.db, turn.id)
  assert list.count(events, fn(found) { found.event.kind == "usage.released" })
    == 1
}

pub fn only_the_matching_journal_batch_acknowledges_the_read_prefix_test() -> Nil {
  use database <- support.with_database
  let ctx = support.hub(database, None) |> support.comparing
  let id = support.fresh("session")
  let turn = support.claimed(ctx, id)
  let tool = history.ModelReply("", "", [history.ToolCall("a", "read", "{}")])
  assert support.call(ctx, turn, turn.token, "events", "work", [
      #("events", history_wire.messages([tool])),
    ]).0
    == 200
  assert correct(ctx, id, "a", "same").0 == 202
  assert pending(ctx, turn) == [#(2, "same")]
  assert correct(ctx, id, "b", "same").0 == 202
  let first = correction(2, "same")
  let second = correction(3, "same")
  assert record(ctx, turn, "open", [first])
    == #(409, "{\"error\":\"calls_open\"}")
  let skipped =
    json.object([
      #("kind", json.string("tool_result")),
      #("call_id", json.string("a")),
      #("content", json.string("skipped")),
    ])
  assert record(ctx, turn, "cut", [skipped, second]).0 == 409
  assert record(ctx, turn, "cut", [skipped, correction(2, "changed")]).0 == 409
  assert pending(ctx, turn) == [#(2, "same"), #(3, "same")]
  assert journal(ctx, turn) == [history.Said(tool)]
  assert record(ctx, turn, "cut", [skipped, first]).0 == 200
  assert record(ctx, turn, "cut", [skipped, second]).0 == 409
  assert record(ctx, turn, "cut", [skipped, first]).0 == 200
  assert pending(ctx, turn) == [#(3, "same")]
  let finish = [
    #("answer", json.string("{\"deltas\":[]}")),
    #("private_draft", json.string("")),
  ]
  assert support.call(ctx, turn, turn.token, "finish", "finish", finish)
    == #(409, "{\"error\":\"steering_pending\"}")
  assert record(ctx, turn, "last", [second]).0 == 200
  assert journal(ctx, turn)
    == [
      history.Said(tool),
      history.Said(history.ToolResult("a", "skipped", None)),
      history.Said(history.User("same")),
      history.Said(history.User("same")),
    ]
  assert support.call(ctx, turn, turn.token, "finish", "finish", finish).0
    == 200
  assert correct(ctx, id, "a", "same").0 == 202
  let assert Ok([_, a, b]) = sessions.read_session(ctx.turns, id)
  assert a.correction == Some(sessions.Read)
    && b.correction == Some(sessions.Read)
}

pub fn stop_and_failure_pass_only_unread_corrections_to_the_next_turn_test() -> Nil {
  use database <- support.with_database
  let ctx = support.hub(database, None)
  use stop <- list.each([True, False])
  let id = support.fresh("session")
  let turn = support.claimed(ctx, id)
  let question = "next " <> id
  assert correct(ctx, id, "a", "already read").0 == 202
  assert correct(ctx, id, "b", question).0 == 202
  assert pending(ctx, turn) == [#(2, "already read"), #(3, question)]
  assert record(ctx, turn, "read", [correction(2, "already read")]).0 == 200
  case stop {
    True -> {
      assert sessions.stop_turn(ctx.turns, id, turn.id)
        == Ok(sessions.StopAsked)
      assert support.call(ctx, turn, turn.token, "steering", "read", []).0
        == 409
      let assert Ok([_, _, queued]) = sessions.read_session(ctx.turns, id)
      assert queued.correction == None && queued.turn == None && queued.waiting
      assert sessions.confirm_stop(ctx.turns, turn.id, 1)
        == Ok(sessions.StopConfirmed)
      assert sessions.confirm_stop(ctx.turns, turn.id, 1)
        == Ok(sessions.StopConfirmedBefore)
    }
    False -> {
      assert sessions.fail_turn(ctx.turns, turn.id, 1, "failed")
        == Ok(sessions.TurnFailed)
      assert sessions.fail_turn(ctx.turns, turn.id, 1, "failed")
        == Ok(sessions.TurnFailedBefore)
    }
  }
  assert correct(ctx, id, "b", question).0 == 202
  let assert Ok([_, delivered, next]) = sessions.read_session(ctx.turns, id)
  assert delivered.correction == Some(sessions.Read) && delivered.turn == None
  let assert Some(active) = next.turn
  let #(_, body) = support.claim_until(ctx, question, 1000)
  assert active.turn_id == support.text_of(body, "turn_id")
  let next_turn = Turn(active.turn_id, support.text_of(body, "token"), "")
  assert pending(ctx, next_turn) == []
  let assert Ok(previous) = sessions.prior_exchanges(ctx.db, active.turn_id)
  assert previous.exchanges == []
}
