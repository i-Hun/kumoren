//// What the list of conversations reads of many sessions at once, on a real
//// PostgreSQL.

import gleam/list
import gleam/option.{None, Some}
import session_activity.{Activity, Turn}
import sessions
import sessions/support
import storage

pub fn a_session_without_a_turn_has_no_activity_test() -> Nil {
  use _, messages, db <- support.with_turns
  let id = support.fresh("activity")
  support.message(messages, id, "Hello")
  assert session_activity.read(db, [id, "unknown"]) == Ok([])
  assert session_activity.read(db, []) == Ok([])
}

pub fn the_running_turn_decides_before_the_latest_one_test() -> Nil {
  use turns, messages, db <- support.with_turns
  let id = support.fresh("activity")
  let first = support.message(messages, id, "One")
  let first = support.open_turn(turns, id, first)
  let assert Ok(_) = sessions.stop_turn(turns, session_id: id, turn_id: first)
  let second = support.message(messages, id, "Two")
  let second = support.open_turn(turns, id, second)
  let assert Ok([Activity(turn_ids:, turn:, seen_mark: None, ..)]) =
    session_activity.read(db, [id])
  assert turn_ids == [first, second]
  assert turn == Turn(second, session_activity.Running)
  let assert Ok(_) = sessions.stop_turn(turns, session_id: id, turn_id: second)
  let assert Ok([Activity(turn:, ..)]) = session_activity.read(db, [id])
  assert turn == Turn(second, session_activity.Stopped)
}

pub fn a_correction_counts_only_for_the_turn_that_has_it_test() -> Nil {
  use turns, messages, db <- support.with_turns
  let id = support.fresh("activity")
  let first =
    support.open_turn(turns, id, support.message(messages, id, "Hello"))
  assert session_activity.interactive(db, "unknown") == Ok(False)
  assert session_activity.interactive(db, first) == Ok(True)
  let assert Ok(Nil) = {
    use tx <- storage.transaction(db, fn(failure) { failure })
    let #(automatic, _) = sessions.in_transaction(tx, True)
    let assert Ok(sessions.Accepted(2)) =
      sessions.accept_message(automatic, id, "job", "Hello", "local")
    Ok(Nil)
  }
  assert session_activity.interactive(db, first) == Ok(False)
  let assert Ok(_) = sessions.stop_turn(turns, session_id: id, turn_id: first)
  let assert Ok([_, sessions.Entry(turn: Some(next), ..)]) =
    sessions.read_session(turns, id)
  assert session_activity.interactive(db, first) == Ok(True)
  assert session_activity.interactive(db, next.turn_id) == Ok(False)
  let assert Ok(_) =
    sessions.stop_turn(turns, session_id: id, turn_id: next.turn_id)
  Nil
}

pub fn a_seen_mark_is_kept_test() -> Nil {
  use turns, messages, db <- support.with_turns
  let id = support.fresh("activity")
  let sequence = support.message(messages, id, "One")
  let _ = support.open_turn(turns, id, sequence)
  let mark = fn() {
    let assert Ok([Activity(seen_mark:, ..)]) = session_activity.read(db, [id])
    seen_mark
  }
  assert session_activity.mark_seen(db, id, "news") == Ok(Nil)
  assert mark() == Some("news")
  assert session_activity.mark_seen(db, id, "news") == Ok(Nil)
  assert session_activity.mark_seen(db, id, "later") == Ok(Nil)
  assert mark() == Some("later")
}

pub fn only_conversations_with_a_running_turn_are_active_test() -> Nil {
  use turns, messages, db <- support.with_turns
  let assert [done, running, quiet] = support.ids("active", 3)
  list.each([done, running, quiet], support.message(messages, _, "Hello"))
  let turn = support.open_turn(turns, done, 1)
  let assert Ok(_) = sessions.stop_turn(turns, session_id: done, turn_id: turn)
  let _ = support.open_turn(turns, running, 1)
  let of = sessions.conversations.running_of(db, [done, running, quiet], 10)
  let assert Ok([entry]) = of
  assert entry.session_id == running
  assert sessions.conversations.running_of(db, [done, quiet], 10) == Ok([])
  let assert Ok(except) =
    sessions.conversations.running_except(db, [running], 9)
  assert !list.any(except, fn(entry) {
    entry.session_id == running || entry.session_id == done
  })
}
