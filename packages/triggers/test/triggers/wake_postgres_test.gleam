//// Process wakes through their public entry on a disposable PostgreSQL.

import envoy
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import pog
import storage
import trigger_erasure
import trigger_wakes
import triggers/sql

fn with_db(run: fn(pog.Connection, String) -> Nil) -> Nil {
  let assert Ok(address) = envoy.get("DATABASE_URL")
  let assert Ok(config) =
    storage.pool(process.new_name("wake_pool"), address, 4)
  let assert Ok(started) = pog.start(config)
  let person = "wake-" <> int.to_string(int.random(1_000_000_000))
  run(started.data, person)
  let assert Ok(Nil) = trigger_erasure.of_person(started.data, person)
  process.send_exit(started.pid)
}

fn open(db: pog.Connection, person: String) -> List(trigger_wakes.Wake) {
  let assert Ok(wakes) = trigger_wakes.open(db)
  list.filter(wakes, fn(wake) { wake.person_id == person })
}

fn at_once(jobs: List(fn() -> a)) -> List(a) {
  let replies: Subject(a) = process.new_subject()
  list.each(jobs, fn(job) {
    process.spawn(fn() { process.send(replies, job()) })
  })
  list.map(jobs, fn(_) {
    let assert Ok(reply) = process.receive(replies, within: 10_000)
    reply
  })
}

pub fn one_person_can_open_eight_wakes_across_sessions_test() -> Nil {
  use db, person <- with_db
  let add = fn(id) { trigger_wakes.add(db, id, person, id, "box", 1, "") }
  let jobs =
    int.range(from: 1, to: 13, with: [], run: list.prepend)
    |> list.map(fn(n) { fn() { add(person <> "-" <> int.to_string(n)) } })
  let replies = at_once(jobs)
  let wakes = open(db, person)
  assert list.count(replies, result.is_ok) == 8
  assert list.count(replies, fn(reply) { reply == Error(trigger_wakes.TooMany) })
    == 4
  assert list.length(wakes) == 8
  let assert [first, ..] = wakes
  assert add(first.id) == Ok(Nil)
  assert add(person) == Error(trigger_wakes.TooMany)
  let assert Ok(Nil) = trigger_wakes.end(db, first.id, "expired")
  assert add(person) == Ok(Nil)
}

pub fn a_session_counts_even_ended_wakes_for_a_day_test() -> Nil {
  use db, person <- with_db
  let session = person <> "-chat"
  let add = fn(id) { trigger_wakes.add(db, id, person, session, "box", 1, "") }
  int.range(from: 1, to: 21, with: [], run: list.prepend)
  |> list.each(fn(n) {
    let id = person <> "-" <> int.to_string(n)
    let assert Ok(Nil) = add(id)
    let assert Ok(Nil) = trigger_wakes.end(db, id, "sent")
  })
  let first = person <> "-1"
  assert add(first) == Ok(Nil)
  assert add(person) == Error(trigger_wakes.TooMany)
  let assert Ok(_) = sql.age_wake(db, first)
  // A different person can also ask to wake this conversation.
  let other = person <> "-other"
  let replies =
    at_once([
      fn() { add(person) },
      fn() { trigger_wakes.add(db, other, other, session, "box", 2, "") },
    ])
  let assert Ok(Nil) = trigger_erasure.of_person(db, other)
  assert list.count(replies, result.is_ok) == 1
  assert list.contains(replies, Error(trigger_wakes.TooMany))
}

pub fn a_repeat_keeps_the_original_job_test() -> Nil {
  use db, person <- with_db
  let id = person <> "-job"
  let session = person <> "-chat"
  let add = fn() {
    trigger_wakes.add(db, id, person, session, "box", 3, "ready")
  }
  assert at_once(list.repeat(add, 4)) == list.repeat(Ok(Nil), 4)
  let assert Ok(Nil) =
    trigger_wakes.add(db, id, person, session, "new", 4, "done")
  let assert [wake] = open(db, person)
  assert wake.id == id
  assert wake.session_id == session
  assert wake.sandbox_name == "box"
  assert wake.process == 3
  assert wake.line == "ready"
  assert wake.age_seconds >= 0
  assert wake.message == None
}

pub fn delivery_retries_keep_the_first_message_and_end_is_final_test() -> Nil {
  use db, person <- with_db
  let id = person <> "-job"
  let add = fn() {
    trigger_wakes.add(db, id, person, person, "box", 1, "ready")
  }
  let assert Ok(Nil) = add()
  assert trigger_wakes.fire(db, id, "ready") == Ok(Some("ready"))
  let assert [wake] = open(db, person)
  assert wake.message == Some("ready")
  assert trigger_wakes.fire(db, id, "exited") == Ok(Some("ready"))
  let assert Ok(Nil) = trigger_wakes.end(db, id, "sent")
  let assert Ok(Nil) = trigger_wakes.end(db, id, "expired")
  let assert Ok(pog.Returned(rows: [delivery], ..)) = sql.wake_delivery(db, id)
  assert delivery.message == None
  assert delivery.outcome == Some("sent")
  let assert Ok(Nil) = add()
  assert trigger_wakes.fire(db, id, "again") == Ok(None)
  assert open(db, person) == []
}

pub fn stop_ends_only_open_wakes_of_that_conversation_test() -> Nil {
  use db, person <- with_db
  let other = person <> "-other"
  let sent = person <> "-sent"
  let add = fn(id, session) {
    let assert Ok(Nil) =
      trigger_wakes.add(db, id, person, session, "box", 1, "")
    let assert Ok(Some(_)) = trigger_wakes.fire(db, id, "ready")
    Nil
  }
  add(sent, person)
  let assert Ok(Nil) = trigger_wakes.end(db, sent, "sent")
  add(person, person)
  add(other, other)
  let assert Ok(Nil) = trigger_wakes.stop(db, person)
  let assert [waiting] = open(db, person)
  assert waiting.id == other
  assert waiting.message == Some("ready")
  let assert Ok(pog.Returned(rows: [stopped], ..)) =
    sql.wake_delivery(db, person)
  assert stopped.outcome == Some("stopped")
  assert stopped.message == None
  let assert Ok(pog.Returned(rows: [done], ..)) = sql.wake_delivery(db, sent)
  assert done.outcome == Some("sent")
}

pub fn erasure_forgets_only_the_requested_sessions_or_person_test() -> Nil {
  use db, person <- with_db
  let first = person <> "-one"
  let second = person <> "-two"
  let assert Ok(Nil) =
    trigger_wakes.add(db, first, person, first, "box", 1, "private")
  let assert Ok(Nil) =
    trigger_wakes.add(db, second, person, second, "box", 2, "private")
  let assert Ok(Nil) = trigger_erasure.of_sessions(db, [first])
  let assert [remaining] = open(db, person)
  assert remaining.id == second
  let assert Ok(Nil) = trigger_erasure.of_person(db, person)
  assert open(db, person) == []
}
