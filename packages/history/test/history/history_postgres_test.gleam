//// The module through its public file on a real PostgreSQL. `DATABASE_URL`
//// must point at a disposable database with every migration applied; without
//// it the tests fail.

import gleam/dict
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/order
import gleam/string
import gleam/time/duration
import gleam/time/timestamp
import history.{
  type HistoryStore, Added, AlreadyThere, CallHeld, CallStarted, Compacted,
  ModelReply, Ready, Recorded, ResultRemoved, ResultRetold, ResultShortened,
  Said, Summarize, Summarized, System, TextPart, ToolCall, ToolResult, User,
}
import history/sql
import history/support
import pog
import storage

/// Records the events with their positions as keys. Returns nothing: a refusal
/// fails the test.
fn record_all(
  store: HistoryStore,
  turn_id: String,
  events: List(history.Event),
) -> Nil {
  list.index_map(events, fn(event, index) {
    let request_key = "event-" <> int.to_string(index + 1)
    assert history.record_event(store, turn_id:, request_key:, event:)
      == Ok(Added(index + 1))
  })
  Nil
}

fn at_once(jobs: List(fn() -> result)) -> List(result) {
  let inbox: Subject(result) = process.new_subject()
  list.each(jobs, fn(job) { process.spawn(fn() { process.send(inbox, job()) }) })
  list.map(jobs, fn(_) {
    let assert Ok(result) = process.receive(inbox, within: 10_000)
    result
  })
}

fn call(id: String) -> history.Event {
  Said(
    ModelReply("I read \"it\"", "I must \"read\"", [
      ToolCall(id, "atlas.read", "{\"a\": 1}"),
    ]),
  )
}

pub fn every_kind_of_event_is_read_back_unchanged_test() -> Nil {
  use store, _ <- support.with_store
  let turn_id = support.fresh_turn()
  let events = [
    Said(System("rules")),
    Said(User("задача 😀")),
    call("a"),
    Said(ToolResult("a", "null \u{0000} character\r\n\t\\", None)),
    call("a"),
    Said(ToolResult("a", "second", Some(string.repeat("0", 64)))),
    call("a"),
    Compacted(ResultShortened(6, 2)),
    Compacted(ResultRetold(6, "told")),
    Compacted(ResultRemoved(6)),
    Compacted(Summarized(4, "summary")),
    Said(ToolResult("a", "", None)),
    Said(ModelReply("", "", [])),
  ]
  record_all(store, turn_id, events)
  assert history.read_history(store, turn_id:)
    == Ok(
      list.index_map(events, fn(event, index) { Recorded(index + 1, event) }),
    )
}

pub fn every_event_has_the_time_of_its_record_test() -> Nil {
  use store, db <- support.with_store
  let turn_id = support.fresh_turn()
  // The clock of the database may differ a little from the one of the test.
  let before = timestamp.add(timestamp.system_time(), duration.seconds(-60))
  record_all(store, turn_id, [Said(User("task")), call("a"), CallStarted("a")])
  let after = timestamp.add(timestamp.system_time(), duration.seconds(60))
  let assert Ok(times) = history.event_times(db, turn_id)
  assert dict.size(times) == 3
  let assert Ok(first) = dict.get(times, 1)
  let assert Ok(second) = dict.get(times, 2)
  let assert Ok(third) = dict.get(times, 3)
  use #(earlier, later) <- list.each([
    #(before, first),
    #(first, second),
    #(second, third),
    #(third, after),
  ])
  assert timestamp.compare(earlier, later) != order.Gt
}

pub fn an_unknown_turn_has_no_times_test() -> Nil {
  use _, db <- support.with_store
  assert history.event_times(db, support.fresh_turn()) == Ok(dict.new())
}

pub fn a_repeat_writes_nothing_test() -> Nil {
  use store, _ <- support.with_store
  let turn_id = support.fresh_turn()
  let record = fn(request_key, event) {
    history.record_event(store, turn_id:, request_key:, event:)
  }
  assert record("a", Said(User("task"))) == Ok(Added(1))
  assert record("b", call("x")) == Ok(Added(2))
  assert record("c", Said(ToolResult("x", "X", None))) == Ok(Added(3))
  // The call has its result, but the same request is not a second result.
  assert record("c", Said(ToolResult("x", "X", None))) == Ok(AlreadyThere(3))
  assert record("b", call("x")) == Ok(AlreadyThere(2))
  assert record("c", Said(ToolResult("x", "Y", None)))
    == Error(history.RequestKeyReused)
  let assert Ok(events) = history.read_history(store, turn_id:)
  assert list.length(events) == 3
}

pub fn a_refused_event_leaves_no_trace_test() -> Nil {
  use store, _ <- support.with_store
  let turn_id = support.fresh_turn()
  let record = fn(request_key, event) {
    history.record_event(store, turn_id:, request_key:, event:)
  }
  assert record("a", Said(ToolResult("x", "", None)))
    == Error(history.UnknownCall)
  assert history.read_history(store, turn_id:) == Ok([])
  record_all(store, turn_id, [Said(User("task")), call("x")])
  assert record("b", Said(User("more"))) == Error(history.CallsOpen)
  assert record("c", Compacted(Summarized(2, "s"))) == Error(history.UnsafeCut)
  assert record("d", Compacted(ResultRemoved(2)))
    == Error(history.UnknownResult)
  assert record("e", Said(ToolResult("x", "", None))) == Ok(Added(3))
}

pub fn equal_requests_at_once_store_one_event_test() -> Nil {
  use store, _ <- support.with_store
  let turn_id = support.fresh_turn()
  let job = fn() {
    history.record_event(
      store,
      turn_id:,
      request_key: "same",
      event: Said(User("task")),
    )
  }
  let results = at_once(list.repeat(job, 20))
  assert list.count(results, fn(result) { result == Ok(Added(1)) }) == 1
  assert list.count(results, fn(result) { result == Ok(AlreadyThere(1)) }) == 19
}

pub fn different_results_at_once_give_the_call_one_result_test() -> Nil {
  use store, _ <- support.with_store
  let turn_id = support.fresh_turn()
  record_all(store, turn_id, [Said(User("task")), call("x")])
  let jobs =
    list.repeat(Nil, 10)
    |> list.index_map(fn(_, index) {
      fn() {
        history.record_event(
          store,
          turn_id:,
          request_key: "result-" <> int.to_string(index),
          event: Said(ToolResult("x", int.to_string(index), None)),
        )
      }
    })
  let results = at_once(jobs)
  assert list.count(results, fn(result) { result == Ok(Added(3)) }) == 1
  assert list.count(results, fn(result) { result == Error(history.UnknownCall) })
    == 9
}

/// The whole cycle: too long, summarised, restored by a store that knows
/// nothing but the database, and the full history as it was.
pub fn the_copy_shrinks_and_the_history_stays_test() -> Nil {
  use store, db <- support.with_store
  let turn_id = support.fresh_turn()
  let content = string.repeat("0123456789", 60)
  let step = [call("a"), Said(ToolResult("a", content, None))]
  let events = [Said(User("task")), ..list.flatten(list.repeat(step, 5))]
  record_all(store, turn_id, events)
  let prepare = fn(store) {
    history.prepare_context(
      store,
      turn_id:,
      summary: None,
      said: [],
      exchanges: [],
      input_tokens: 1500,
      full_tokens: 1500,
      result_bytes: 300,
      image_tokens: 0,
      density: None,
    )
  }
  let assert Ok(before) = history.read_history(store, turn_id:)
  // One summary at a time: each round pays for what fits into its request.
  let _ = summarize_rounds(store, turn_id, prepare, 1)
  let restored = history.postgres(db)
  let assert Ok(Ready(messages: [User("task"), User(summary), ..rest], tokens:)) =
    prepare(restored)
  assert summary == "Summary of the earlier work:\nread four times"
  assert tokens <= 1500
  let assert Ok(ToolResult("a", short, None)) = list.last(rest)
  assert string.length(short) < string.length(content)
  assert history.read_result(
      restored,
      turn_id:,
      result: 11,
      offset: 0,
      bytes: 10_000,
    )
    == Ok(history.Part(content:, next: None, total_bytes: 600))
  let assert Ok(after) = history.read_history(restored, turn_id:)
  assert list.take(after, 11) == before
}

/// Plans, records the summary the planner asked for, and plans again: the
/// copy shrinks by one summary round each time.
fn summarize_rounds(
  store: HistoryStore,
  turn_id: String,
  prepare: fn(HistoryStore) -> Result(history.Context, history.Refusal),
  round: Int,
) -> #(List(history.Message), Int) {
  assert round < 10
  case prepare(store) {
    Ok(Ready(messages:, tokens:)) -> #(messages, tokens)
    Ok(Summarize(through:, source:, ..)) -> {
      assert source != []
      let assert Ok(Added(_)) =
        history.record_event(
          store,
          turn_id:,
          request_key: "summary-" <> int.to_string(round),
          event: Compacted(Summarized(through, "read four times")),
        )
      summarize_rounds(store, turn_id, prepare, round + 1)
    }
    Ok(history.TooLarge(..)) -> panic as "too large"
    Error(_) -> panic as "refused"
  }
}

pub fn a_turn_does_not_see_another_test() -> Nil {
  use store, _ <- support.with_store
  let turn_id = support.fresh_turn()
  record_all(store, turn_id, [
    Said(User("task")),
    call("a"),
    Said(ToolResult("a", "secret", None)),
  ])
  let read = fn(turn_id) {
    history.read_result(store, turn_id:, result: 3, offset: 0, bytes: 100)
  }
  let assert Ok(_) = read(turn_id)
  assert read(support.fresh_turn()) == Error(history.UnknownResult)
}

pub fn the_database_refuses_a_change_test() -> Nil {
  use store, db <- support.with_store
  let turn_id = support.fresh_turn()
  record_all(store, turn_id, [Said(User("task"))])
  let assert Error(pog.PostgresqlError(message: changed, ..)) =
    sql.change_event(db, turn_id)
  let assert Error(pog.PostgresqlError(message: emptied, ..)) =
    sql.truncate_events(db)
  assert [changed, emptied] == list.repeat("history.event is append-only", 2)
  assert history.read_history(store, turn_id:)
    == Ok([Recorded(1, Said(User("task")))])
  // Only erasure takes a journal away, and then whole (ADR-0103).
  assert history.erase(db, [turn_id]) == Ok(Nil)
  assert history.read_history(store, turn_id:) == Ok([])
}

fn add_part(
  db: pog.Connection,
  turn_id: String,
  text: String,
) -> Result(Int, history.Refusal) {
  storage.transaction(
    db,
    on_failure: fn(failure) { history.Failed(string.inspect(failure)) },
    run: history.add_text_part(_, turn_id:, text:),
  )
}

pub fn parts_of_a_text_are_numbered_within_their_turn_test() -> Nil {
  use store, db <- support.with_store
  let #(turn_id, other) = #(support.fresh_turn(), support.fresh_turn())
  assert history.text_parts(store, turn_id:, from: 1, to: 9) == Ok([])
  assert add_part(db, turn_id, "При") == Ok(1)
  assert add_part(db, turn_id, "вет 😀\n") == Ok(2)
  assert add_part(db, other, "other") == Ok(1)
  assert add_part(db, turn_id, " ") == Ok(3)
  assert history.text_parts(store, turn_id:, from: 1, to: 2)
    == Ok([TextPart(1, "При"), TextPart(2, "вет 😀\n")])
  assert history.text_parts(store, turn_id:, from: 3, to: 100)
    == Ok([TextPart(3, " ")])
  assert add_part(db, turn_id, "\u{0000}") == Error(history.NullCharacter)
  assert add_part(db, turn_id, "") == Error(history.EmptyText)
  assert history.text_parts(store, turn_id:, from: 0, to: 1)
    == Error(history.InvalidNumber)
}

type NotStored {
  StoreFailed(storage.Failure)
  LaterStepFailed
}

pub fn a_part_is_rolled_back_with_its_transaction_test() -> Nil {
  use store, db <- support.with_store
  let turn_id = support.fresh_turn()
  let assert Error(LaterStepFailed) =
    storage.transaction(db, on_failure: StoreFailed, run: fn(tx) {
      assert history.add_text_part(tx, turn_id:, text: "a") == Ok(1)
      Error(LaterStepFailed)
    })
  assert history.text_parts(store, turn_id:, from: 1, to: 1) == Ok([])
}

pub fn a_part_never_changes_but_may_be_deleted_test() -> Nil {
  use store, db <- support.with_store
  let turn_id = support.fresh_turn()
  assert add_part(db, turn_id, "a") == Ok(1)
  assert add_part(db, turn_id, "b") == Ok(2)
  let assert Error(pog.PostgresqlError(message:, ..)) =
    sql.change_text_part(db, turn_id)
  assert message == "history.text_part is never changed, only deleted"
  let assert Ok(_) = sql.delete_text_part(db, turn_id, 1)
  assert history.text_parts(store, turn_id:, from: 1, to: 2)
    == Ok([TextPart(2, "b")])
}

fn record_list(
  db: pog.Connection,
  turn_id: String,
  request_key: String,
  events: List(history.Event),
) -> Result(history.WriteResult, history.Refusal) {
  storage.transaction(db, on_failure: fn(_) { history.TryAgain }, run: fn(tx) {
    history.record_batch(tx, turn_id:, request_key:, events:, replay: None)
  })
}

pub fn a_list_is_stored_whole_or_not_at_all_test() -> Nil {
  use store, db <- support.with_store
  let turn_id = support.fresh_turn()
  let step = [
    Said(User("task")),
    call("a"),
    CallStarted("a"),
    CallHeld("a"),
    CallStarted("a"),
    Said(ToolResult("a", "A", None)),
  ]
  // The last event has no open call, so the whole list is refused.
  assert record_list(
      db,
      turn_id,
      "k",
      list.append(step, [Said(ToolResult("a", "again", None))]),
    )
    == Error(history.UnknownCall)
  assert history.read_history(store, turn_id:) == Ok([])
  assert record_list(db, turn_id, "k", step) == Ok(history.Written)
  // A repeat after a lost reply writes nothing, and a longer list is refused.
  assert record_list(db, turn_id, "k", step) == Ok(history.Replayed)
  assert record_list(db, turn_id, "k", list.append(step, [call("b")]))
    == Error(history.RequestKeyReused)
  assert history.read_history(store, turn_id:)
    == Ok(list.index_map(step, fn(event, index) { Recorded(index + 1, event) }))
}

pub fn the_list_belongs_to_the_transaction_of_the_caller_test() -> Nil {
  use store, db <- support.with_store
  let turn_id = support.fresh_turn()
  assert storage.transaction(
      db,
      on_failure: fn(_) { history.TryAgain },
      run: fn(tx) {
        let events = [Said(User("task"))]
        let assert Ok(history.Written) =
          history.record_batch(
            tx,
            turn_id:,
            request_key: "k",
            events:,
            replay: None,
          )
        Error(history.CallsOpen)
      },
    )
    == Error(history.CallsOpen)
  assert history.read_history(store, turn_id:) == Ok([])
}
