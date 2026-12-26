//// The history of a turn over HTTP: written under the claim, read back after a
//// crash, and turned into the working copy of the model.

import agent_loop
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import history
import hub/context.{type Context, Context}
import hub/context_plan
import hub/handoff
import hub/history_wire
import hub/support.{type Turn}
import models
import storage

const claim_lost = #(409, "{\"error\":\"claim_lost\"}")

const recorded = #(200, "{\"state\":\"recorded\"}")

fn event(kind: String, fields: List(#(String, Json))) -> Json {
  json.object([#("kind", json.string(kind)), ..fields])
}

fn user(text: String) -> Json {
  event("user", [#("text", json.string(text))])
}

fn reply(text: String, call_ids: List(String)) -> Json {
  let call = fn(id) {
    json.object([
      #("id", json.string(id)),
      #("name", json.string("atlas.read")),
      #("arguments", json.string("{\"report\":\"a\"}")),
    ])
  }
  event("assistant", [
    #("text", json.string(text)),
    #("reasoning", json.string("I must read")),
    #("tool_calls", json.array(call_ids, call)),
  ])
}

fn mark(kind: String, call_id: String) -> Json {
  event(kind, [#("call_id", json.string(call_id))])
}

fn result(call_id: String, content: String) -> Json {
  event("tool_result", [
    #("call_id", json.string(call_id)),
    #("content", json.string(content)),
  ])
}

fn summary(through: Int, text: String) -> Json {
  event("summary", [
    #("through", json.int(through)),
    #("text", json.string(text)),
  ])
}

fn ask(
  context: Context,
  turn: Turn,
  action: String,
  key: String,
  body: List(#(String, Json)),
) -> #(Int, String) {
  support.call(context, turn, turn.token, action, key, body)
}

fn record(
  context: Context,
  turn: Turn,
  key: String,
  events: List(Json),
) -> #(Int, String) {
  ask(context, turn, "events", key, [
    #("events", json.preprocessed_array(events)),
  ])
}

fn journal(context: Context, turn: Turn) -> String {
  let assert #(200, body) = ask(context, turn, "history", "h", [])
  body
}

fn prepare(context: Context, turn: Turn) -> #(Int, String) {
  ask(context, turn, "context", "c", [#("tools_bytes", json.int(2))])
}

fn new_turn() -> #(Context, Turn) {
  let context = support.hub(support.database(), None)
  #(context, support.claimed(context, support.fresh("s")))
}

fn error(status: Int, code: String) -> #(Int, String) {
  #(status, "{\"error\":\"" <> code <> "\"}")
}

pub fn the_events_of_a_turn_are_read_back_in_order_test() -> Nil {
  let #(context, turn) = new_turn()
  let events = [
    event("system", [#("text", json.string("rules"))]),
    user("task"),
    reply("I read", ["a"]),
    mark("started", "a"),
    mark("held", "a"),
    mark("started", "a"),
    result("a", "A \u{0000}"),
  ]
  let written =
    json.object([#("entries", json.preprocessed_array(events))])
    |> json.to_string
  assert record(context, turn, "k", events) == recorded
  assert journal(context, turn) == written
  // The reply was lost: the same request writes nothing.
  assert record(context, turn, "k", events) == recorded
  assert journal(context, turn) == written
}

/// An engine from before the reasoning was kept writes none.
pub fn an_entry_without_reasoning_is_accepted_test() -> Nil {
  let old = "{\"kind\":\"assistant\",\"text\":\"a\",\"tool_calls\":[]}"
  assert json.parse(old, history_wire.event_decoder())
    == Ok(history.Said(history.ModelReply("a", "", [])))
  let event = json.to_string(reply("a", ["c"]))
  let assert Ok(history.Said(message)) =
    json.parse(event, history_wire.event_decoder())
  assert json.to_string(history_wire.messages([message])) == "[" <> event <> "]"
}

pub fn a_refused_list_leaves_nothing_test() -> Nil {
  let #(context, turn) = new_turn()
  assert record(context, turn, "k", [user("task"), result("x", "?")])
    == error(409, "unknown_call")
  assert record(context, turn, "k", [event("other", [])])
    == error(422, "invalid_body")
  assert record(context, turn, "k", []) == error(422, "invalid_body")
  assert journal(context, turn) == "{\"entries\":[]}"
}

pub fn a_started_call_is_not_started_again_test() -> Nil {
  let #(context, turn) = new_turn()
  let step = [user("task"), reply("", ["a"]), mark("started", "a")]
  assert record(context, turn, "k", step) == recorded
  assert record(context, turn, "l", [mark("started", "a")])
    == error(409, "call_started_before")
}

/// The check of the claim and the write are one transaction: the engine that
/// lost the turn adds nothing to the history that the new one continues.
pub fn a_lost_claim_writes_no_event_test() -> Nil {
  use database <- support.with_database
  let context = support.hub(database, None)
  support.drain(context)
  let session = support.fresh("s")
  let assert #(202, _) = support.message(context, session, "Compare")
  let short = Context(..context, claim_seconds: 1)
  let take = fn(context) {
    let key = support.fresh("claim")
    let assert #(200, body) = support.claim(context, key)
    support.Turn(
      id: support.text_of(body, "turn_id"),
      token: support.text_of(body, "token"),
      claim_key: key,
    )
  }
  let old = take(short)
  assert record(short, old, "k", [user("task")]) == recorded
  process.sleep(1100)
  // The lease ran out, and nobody took the turn yet.
  assert record(context, old, "l", [reply("late", [])]) == claim_lost
  let new = take(context)
  assert new.id == old.id
  assert record(context, old, "l", [reply("late", [])]) == claim_lost
  assert ask(context, old, "edit-result", "e", [
      #("result", json.int(1)),
      #("action", json.string("remove")),
    ])
    == claim_lost
  list.each(["history", "context", "list-results", "read-result"], fn(action) {
    assert ask(context, old, action, "k", [
        #("tools_bytes", json.int(0)),
        #("result", json.int(1)),
        #("offset", json.int(0)),
      ])
      == claim_lost
  })
  assert !string.contains(journal(context, new), "late")
  assert record(context, new, "l", [reply("mine", [])]) == recorded
}

/// While an event waits to be written, its lease may run out. The turn stays
/// with its engine until the write is done, so no other engine continues a
/// history that still changes.
pub fn a_turn_is_not_taken_while_its_event_is_written_test() -> Nil {
  use database <- support.with_database
  let context = support.hub(database, None)
  support.drain(context)
  let session = support.fresh("s")
  let assert #(202, _) = support.message(context, session, "Compare")
  let short = Context(..context, claim_seconds: 1)
  let key = support.fresh("claim")
  let assert #(200, body) = support.claim(short, key)
  let turn =
    support.Turn(
      id: support.text_of(body, "turn_id"),
      token: support.text_of(body, "token"),
      claim_key: key,
    )
  let locked = process.new_subject()
  let written = process.new_subject()
  process.spawn(fn() {
    let release = process.new_subject()
    let assert Error(Nil) = {
      use tx <- storage.transaction(support.database(), fn(_) { Nil })
      let assert Ok(history.Written) =
        history.record_batch(
          tx,
          turn_id: turn.id,
          request_key: "x",
          events: [history.Said(history.User("never stored"))],
          replay: None,
        )
      process.send(locked, release)
      let assert Ok(Nil) = process.receive(release, within: 10_000)
      Error(Nil)
    }
  })
  let assert Ok(release) = process.receive(locked, within: 5000)
  process.spawn(fn() {
    let short = Context(..short, db: support.database())
    process.send(written, record(short, turn, "k", [user("task")]))
  })
  process.sleep(1500)
  assert support.claim(context, support.fresh("claim")).0 != 200
  process.send(release, Nil)
  assert process.receive(written, within: 5000) == Ok(recorded)
  // Nothing holds the turn any more.
  let assert #(200, body) = support.claim(context, support.fresh("claim"))
  assert support.text_of(body, "turn_id") == turn.id
}

pub fn a_finished_turn_takes_no_event_test() -> Nil {
  let #(context, turn) = new_turn()
  let assert #(200, _) =
    ask(context, turn, "fail", "f", [#("code", json.string("stopped"))])
  assert record(context, turn, "k", [user("task")])
    == error(409, "turn_finished")
}

fn state(body: String) -> String {
  support.text_of(body, "state")
}

pub fn a_large_result_is_short_in_the_copy_and_full_on_request_test() -> Nil {
  let #(context, turn) = new_turn()
  let context = Context(..context, input_tokens: 8192)
  let content = string.repeat("0123456789", 1000)
  assert record(context, turn, "k", [
      user("task"),
      reply("", ["a"]),
      result("a", content),
    ])
    == recorded
  let assert #(200, body) = prepare(context, turn)
  assert state(body) == "ready"
  assert string.contains(body, "[tool result 3: ")
  assert !string.contains(body, content)
  assert read_all(context, turn, 0, "") == content
  assert ask(context, turn, "read-result", "r", [
      #("result", json.int(2)),
      #("offset", json.int(0)),
    ])
    == error(404, "unknown_result")
}

fn read_all(context: Context, turn: Turn, offset: Int, read: String) -> String {
  let assert #(200, body) =
    ask(context, turn, "read-result", "r", [
      #("result", json.int(3)),
      #("offset", json.int(offset)),
    ])
  // A part comes back to the model as a result, so it must not be cut again.
  assert string.length(support.text_of(body, "content")) < 8192 / 4
  let read = read <> support.text_of(body, "content")
  let assert Ok(next) =
    json.parse(body, decode.at(["next"], decode.optional(decode.int)))
  case next {
    option.Some(next) -> read_all(context, turn, next, read)
    None -> read
  }
}

pub fn the_model_edits_its_copy_and_the_history_stays_test() -> Nil {
  let #(context, turn) = new_turn()
  let content = string.repeat("x", 900)
  assert record(context, turn, "k", [
      user("task"),
      reply("", ["a"]),
      result("a", content),
    ])
    == recorded
  let before = journal(context, turn)
  let edit = fn(key, action, extra) {
    ask(context, turn, "edit-result", key, [
      #("result", json.int(3)),
      #("action", json.string(action)),
      ..extra
    ])
  }
  let sees = fn(text) {
    let assert #(200, body) = prepare(context, turn)
    string.contains(body, text)
  }
  assert sees(content)
  assert edit("e1", "shorten", [#("bytes", json.int(30))]).0 == 200
  assert sees("870 bytes left out here")
  assert edit("e2", "retell", [#("text", json.string("only x"))]).0 == 200
  assert sees("only x")
  assert edit("e3", "remove", []).0 == 200
  assert sees("[tool result 3: removed")
  assert edit("e4", "burn", []) == error(422, "invalid_body")
  assert edit("e5", "retell", [#("text", json.string(" "))])
    == error(422, "empty_summary")
  assert journal(context, turn) == before
  let assert #(200, listed) = ask(context, turn, "list-results", "l", [])
  assert listed
    == "{\"results\":[{\"result\":3,\"tool\":\"atlas.read\",\"arguments\":\"{\\\"report\\\":\\\"a\\\"}\",\"bytes\":900,\"in_summary\":false}]}"
}

fn steps(count: Int) -> List(Json) {
  let numbers =
    list.repeat(Nil, count) |> list.index_map(fn(_, index) { index })
  list.flat_map(numbers, fn(number) {
    let id = "c" <> int.to_string(number)
    [
      reply("", [id]),
      mark("started", id),
      result(id, string.repeat("y", 1500)),
    ]
  })
}

/// Too long, summarised, ready again, and an unfinished call survives it.
pub fn a_long_history_is_summarised_and_the_open_call_stays_test() -> Nil {
  let #(context, turn) = new_turn()
  let context = Context(..context, input_tokens: 8192)
  let events = [user("task"), ..steps(8)]
  assert record(context, turn, "k", events) == recorded
  let assert #(200, body) = prepare(context, turn)
  assert state(body) == "summarize"
  let assert Ok(through) = json.parse(body, decode.at(["through"], decode.int))
  assert string.contains(body, "\"source\":[{\"kind\":\"assistant\"")
  assert record(context, turn, "s", [summary(2, "cut")])
    == error(409, "unsafe_cut")
  assert record(context, turn, "s", [summary(through, "eight reads")])
    == error(409, "unsafe_cut")
  let provider =
    models.provider(fn(_) {
      Ok(models.Answer(
        support.model,
        "{\"content\":\"eight reads\",\"tool_calls\":[]}",
        100,
        10,
        0,
        0,
      ))
    })
  let context = Context(..context, provider: Some(provider))
  let assert Ok(history.Summarize(cut, source, tokens, _)) =
    context_plan.plan(context, turn.id, 2)
  assert cut == through
  let key = "summary-" <> int.to_string(cut)
  let input = handoff.cold(source, tokens, "[]")
  let assert #(200, paid) =
    ask(
      context,
      turn,
      "model-calls",
      key,
      support.model_body_with(support.model, input),
    )
  let text = support.text_of(support.text_of(paid, "output"), "content")
  assert record(context, turn, key, [summary(through, text)]) == recorded
  assert record(context, turn, key, [summary(through, "forged")])
    == error(409, "unsafe_cut")
  let assert #(200, body) = prepare(context, turn)
  assert state(body) == "ready"
  assert string.contains(body, "Summary of the earlier work:\\neight reads")
  let assert #(200, listed) = ask(context, turn, "list-results", "l", [])
  assert string.contains(listed, "\"in_summary\":true")

  let open = [reply("", ["z"]), mark("started", "z")]
  assert record(context, turn, "o", open) == recorded
  assert prepare(context, turn) == error(409, "calls_open")
  // The summary is no entry of the journal: the loop never wrote it.
  assert journal(context, turn)
    == json.object([
      #("entries", json.preprocessed_array(list.append(events, open))),
    ])
    |> json.to_string
  assert record(context, turn, "u", [result("z", "outcome unknown")])
    == recorded
  let assert #(200, body) = prepare(context, turn)
  assert string.contains(body, "\"id\":\"z\"")
  assert string.contains(body, "outcome unknown")
}

pub fn a_task_over_the_limit_is_an_outcome_of_ours_test() -> Nil {
  let #(context, turn) = new_turn()
  let context = Context(..context, input_tokens: 8192)
  assert record(context, turn, "k", [user(string.repeat("x", 9000))])
    == recorded
  assert prepare(context, turn) == error(409, "context_too_large")
  // Tools that leave no room for a message are the same outcome.
  assert ask(context, turn, "context", "c", [#("tools_bytes", json.int(8190))])
    == error(409, "context_too_large")
  assert ask(context, turn, "context", "c", [#("tools_bytes", json.int(-1))])
    == error(422, "invalid_body")
}

pub fn another_turn_does_not_reach_the_history_test() -> Nil {
  let #(context, turn) = new_turn()
  let other = support.claimed(context, support.fresh("s"))
  assert record(context, turn, "k", [user("secret")]) == recorded
  let actions = [
    "events", "history", "context", "list-results", "read-result", "edit-result",
  ]
  use action <- list.each(actions)
  assert support.call(context, turn, other.token, action, "k", [])
    == error(403, "other_turn")
}

/// Cyrillic takes two bytes per letter and about five bytes per token, so the
/// count in bytes would summarise a history that the model can still take.
pub fn russian_history_is_measured_by_the_provider_test() -> Nil {
  let #(context, turn) = new_turn()
  let context = Context(..context, input_tokens: 8192)
  let text = string.repeat("Проверь журнал задачи и напиши итог. ", 20)
  let exchange = fn(number) {
    let call = "c" <> int.to_string(number)
    [reply("", [call]), mark("started", call), result(call, text)]
  }
  let events = [
    user("Разбери журнал"),
    ..list.flat_map([1, 2, 3, 4, 5, 6, 7, 8], exchange)
  ]
  assert record(context, turn, "k", events) == recorded
  let assert #(200, body) = prepare(context, turn)
  assert state(body) == "summarize"

  // The provider counts the request of the last reply: a token per five bytes.
  let message = agent_loop.user_message(string.repeat("я", 5000))
  let input =
    "{\"messages\":" <> agent_loop.messages_json([message]) <> ",\"tools\":[]}"
  let provider =
    models.provider(fn(_) {
      Ok(models.Answer(
        support.model,
        "{\"content\":\"done\",\"tool_calls\":[]}",
        2000,
        10,
        0,
        0,
      ))
    })
  let context = Context(..context, provider: Some(provider))
  let assert #(200, _) =
    ask(
      context,
      turn,
      "model-calls",
      "model-8",
      support.model_body_with(support.model, input),
    )
  let assert #(200, body) = prepare(context, turn)
  assert state(body) == "ready"
}
