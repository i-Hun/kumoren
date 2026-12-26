//// Real engines racing the arrival of more messages in the same session.

import gleam/list
import gleam/option.{None, Some}
import gleam/result
import pog
import sessions
import sessions/support
import storage

fn send(
  db: pog.Connection,
  id: String,
  key: String,
  text: String,
) -> Result(sessions.Receipt, sessions.Refusal) {
  use tx <- storage.transaction(db, fn(failure) {
    case failure {
      storage.Unavailable -> sessions.TryAgain
      storage.Constraint(name) -> sessions.StoreDefect(name)
      storage.Defect(detail) -> sessions.StoreDefect(detail)
    }
  })
  let #(messages, turns) = sessions.in_transaction(tx, False)
  use receipt <- result.try(sessions.accept_message(
    messages,
    id,
    key,
    text,
    "local",
  ))
  sessions.open_turn(turns, support.fresh("turn"), id, receipt.sequence)
  |> result.replace(receipt)
}

fn take(turns: sessions.TurnStore, question: String) -> String {
  let assert Ok(sessions.Claimed(turn_id:, question: asked, claim_number: 1, ..)) =
    sessions.claim_turn(
      turns,
      support.fresh("worker"),
      3600,
      sessions.without_sandboxes,
    )
  assert asked == question
  assert sessions.claim_turn(
      turns,
      support.fresh("worker"),
      3600,
      sessions.without_sandboxes,
    )
    == Ok(sessions.NothingToClaim)
  turn_id
}

pub fn concurrent_submissions_and_completion_keep_the_inbox_in_sequence_test() -> Nil {
  use turns, _, db <- support.with_turns
  support.drain(turns, 1)
  let id = support.fresh("session")
  assert send(db, id, "first", "first") == Ok(sessions.Accepted(1))
  let first = take(turns, "first")
  let finish = fn() { sessions.complete_turn(turns, first, 1, "done", "") }
  let jobs =
    list.map(support.ids("request", 10), fn(key) {
      fn() { send(db, id, key, key) |> result.replace(Nil) }
    })
  let results =
    support.at_once([fn() { finish() |> result.replace(Nil) }, ..jobs])
  assert list.all(results, fn(value) { value == Ok(Nil) })
  assert send(db, id, "first", "first") == Ok(sessions.Replayed(1))
  let assert Ok([opening, next, ..rest]) = sessions.read_session(turns, id)
  assert list.length(rest) == 9
  // Only the winner of the session lock decides which turn gets the edits.
  let #(active, edits) = case opening.turn {
    Some(sessions.Turn(_, sessions.Done("done", ""))) -> {
      assert finish() == Ok(sessions.CompletedBefore)
      #(take(turns, next.text), rest)
    }
    Some(sessions.Turn(_, sessions.Running)) -> {
      assert finish() == Ok(sessions.SteeringPending)
      #(first, [next, ..rest])
    }
    None
    | Some(sessions.Turn(_, sessions.Waiting))
    | Some(sessions.Turn(_, sessions.Stopping))
    | Some(sessions.Turn(_, sessions.Stopped))
    | Some(sessions.Turn(_, sessions.Done(..)))
    | Some(sessions.Turn(_, sessions.Failed(_))) ->
      panic as "unexpected race outcome"
  }
  assert list.all(edits, fn(entry) {
    entry.turn == None && entry.correction == Some(sessions.Unread)
  })
  assert sessions.complete_turn(turns, active, 1, "premature", "")
    == Ok(sessions.SteeringPending)
  // Failure gives the same ordered suffix back to the scheduler exactly once.
  assert sessions.fail_turn(turns, active, 1, "failed")
    == Ok(sessions.TurnFailed)
  list.each(edits, fn(entry) {
    let turn = take(turns, entry.text)
    assert sessions.complete_turn(turns, turn, 1, "answer", "")
      == Ok(sessions.Completed)
  })
  assert sessions.claim_turn(
      turns,
      support.fresh("worker"),
      60,
      sessions.without_sandboxes,
    )
    == Ok(sessions.NothingToClaim)
}

pub fn a_reclaim_keeps_the_slot_and_fences_the_old_engine_test() -> Nil {
  use turns, _, db <- support.with_turns
  support.drain(turns, 1)
  let id = support.fresh("session")
  assert send(db, id, "a", "first") == Ok(sessions.Accepted(1))
  let assert Ok(sessions.Claimed(turn_id:, claim_number: 1, ..)) =
    sessions.claim_turn(
      turns,
      support.fresh("old"),
      1,
      sessions.without_sandboxes,
    )
  assert send(db, id, "b", "next") == Ok(sessions.Accepted(2))
  support.wait_for_the_end_of_a_short_lease()
  let key = support.fresh("new")
  let reclaimed =
    sessions.claim_turn(turns, key, 60, sessions.without_sandboxes)
  assert reclaimed == Ok(sessions.Claimed(turn_id, id, "first", 2, ""))
  assert sessions.claim_turn(turns, key, 60, sessions.without_sandboxes)
    == reclaimed
  assert sessions.complete_turn(turns, turn_id, 1, "late", "")
    == Error(sessions.ClaimLost)
  assert sessions.claim_turn(
      turns,
      support.fresh("other"),
      60,
      sessions.without_sandboxes,
    )
    == Ok(sessions.NothingToClaim)
  assert sessions.complete_turn(turns, turn_id, 2, "answer", "")
    == Ok(sessions.SteeringPending)
  assert sessions.fail_turn(turns, turn_id, 2, "failed")
    == Ok(sessions.TurnFailed)
  let next = take(turns, "next")
  assert support.kinds(support.events(db, next))
    == ["turn.opened", "turn.claimed"]
}

pub fn queued_replay_failure_and_both_kinds_of_stop_test() -> Nil {
  use turns, _, db <- support.with_turns
  support.drain(turns, 1)
  let id = support.fresh("session")
  assert send(db, id, "a", "a") == Ok(sessions.Accepted(1))
  let a = take(turns, "a")
  let jobs = list.repeat(fn() { send(db, id, "b", "b") }, 12)
  let results = support.at_once(jobs)
  assert list.count(results, fn(r) { r == Ok(sessions.Accepted(2)) }) == 1
  assert list.count(results, fn(r) { r == Ok(sessions.Replayed(2)) }) == 11
  assert send(db, id, "b", "other") == Error(sessions.RequestKeyReused)
  assert send(db, id, "c", "c") == Ok(sessions.Accepted(3))
  assert sessions.fail_turn(turns, a, 1, "failed") == Ok(sessions.TurnFailed)
  assert sessions.fail_turn(turns, a, 1, "failed")
    == Ok(sessions.TurnFailedBefore)
  let b = take(turns, "b")
  assert sessions.stop_turn(turns, id, b) == Ok(sessions.StopAsked)
  assert send(db, id, "d", "d") == Ok(sessions.Accepted(4))
  assert sessions.claim_turn(
      turns,
      support.fresh("worker"),
      60,
      sessions.without_sandboxes,
    )
    == Ok(sessions.NothingToClaim)
  assert sessions.confirm_stop(turns, b, 1) == Ok(sessions.StopConfirmed)
  let assert Ok([_, _, c, d]) = sessions.read_session(turns, id)
  let assert Some(turn) = c.turn
  assert d.turn == None
  assert sessions.stop_turn(turns, id, turn.turn_id) == Ok(sessions.StoppedNow)
  assert sessions.confirm_stop(turns, b, 1) == Ok(sessions.StopConfirmedBefore)
  let _ = take(turns, "d")
  Nil
}

pub fn the_silent_engine_closer_also_opens_the_next_turn_test() -> Nil {
  use turns, _, db <- support.with_turns
  support.drain(turns, 1)
  support.close_all(turns)
  let id = support.fresh("session")
  assert send(db, id, "a", "a") == Ok(sessions.Accepted(1))
  let assert Ok(sessions.Claimed(turn_id:, ..)) =
    sessions.claim_turn(
      turns,
      support.fresh("worker"),
      1,
      sessions.without_sandboxes,
    )
  assert sessions.stop_turn(turns, id, turn_id) == Ok(sessions.StopAsked)
  assert send(db, id, "b", "b") == Ok(sessions.Accepted(2))
  support.wait_for_the_end_of_a_short_lease()
  assert sessions.close_stopped(turns) == Ok(Some(turn_id))
  let _ = take(turns, "b")
  Nil
}
