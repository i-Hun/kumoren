//// The first change holds the session until PostgreSQL sees the second waiting.

import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import pog
import session_queue
import sessions
import sessions/lock_holder/sql as locks
import sessions/support
import storage

fn await_waiter(tx: pog.Connection, attempts: Int) -> Nil {
  let assert Ok(waiters) = locks.waiting_on_us(tx)
  case waiters.rows {
    [] if attempts > 0 -> {
      process.sleep(10)
      await_waiter(tx, attempts - 1)
    }
    _ -> {
      assert waiters.count == 1
    }
  }
}

fn race(
  db: pog.Connection,
  first: fn(pog.Connection) -> Nil,
  second: fn(pog.Connection) -> Nil,
) -> Nil {
  let done = process.new_subject()
  let assert Ok(Nil) = {
    use tx <- storage.transaction(db, fn(error) { error })
    first(tx)
    process.spawn(fn() { process.send(done, second(db)) })
    await_waiter(tx, 200)
    Ok(Nil)
  }
  assert process.receive(done, within: 3000) == Ok(Nil)
}

type Action {
  Cancel
  Reorder
}

fn competing(action: Action, edit_first: Bool) -> Nil {
  use turns, messages, db <- support.with_turns
  support.drain(turns, 1)
  let id = support.fresh("queue")
  let one = support.message(messages, id, "one")
  let two = support.message(messages, id, "two")
  let edit = fn(conn) {
    let result = case action {
      Cancel -> session_queue.cancel(conn, id, one)
      Reorder -> session_queue.reorder(conn, id, [two, one])
    }
    case edit_first {
      True -> {
        assert result == Ok(Nil)
      }
      False -> {
        assert result == Error(session_queue.MessageTaken)
      }
    }
  }
  let opening = fn(conn) {
    let turn = support.fresh("turn")
    let opened =
      sessions.open_turn(sessions.postgres_turns(conn), turn, id, one)
    case edit_first {
      True -> {
        assert opened == Ok(sessions.Queued)
      }
      False -> {
        assert opened == Ok(sessions.Opened(turn))
      }
    }
  }
  case edit_first {
    True -> race(db, edit, opening)
    False -> race(db, opening, edit)
  }
  let turn =
    claim(turns, case edit_first {
      True -> "two"
      False -> "one"
    })
  let assert Ok(previous) = sessions.prior_exchanges(db, turn)
  assert previous.exchanges == []
  assert sessions.complete_turn(turns, turn, 1, "answer", "")
    == Ok(sessions.Completed)
  case action, edit_first {
    Cancel, True -> {
      assert session_queue.cancel(db, id, one) == Ok(Nil)
      let assert Ok([cancelled, _]) = sessions.read_session(turns, id)
      assert cancelled.turn == None && !cancelled.waiting
      assert cancelled.correction == Some(sessions.Cancelled)
    }
    Reorder, True -> {
      let next = claim(turns, "one")
      assert sessions.previous_turn(db, next) == Ok(Some(turn))
      let assert Ok(history) = sessions.prior_exchanges(db, next)
      assert history.exchanges == [#(two, ["two"], "answer")]
      let assert Ok(Nil) = {
        use tx <- storage.transaction(db, fn(error) { error })
        let assert Ok(_) = sessions.lock_claim(tx, id, next, 1)
        assert sessions.save_summary(tx, next, "cut", two, "summary") == Ok(Nil)
        Ok(Nil)
      }
      let assert Ok(covered) = sessions.prior_exchanges(db, next)
      assert covered.said == ["two"] && covered.exchanges == []
      assert sessions.complete_turn(turns, next, 1, "done", "")
        == Ok(sessions.Completed)
      let third =
        support.open_turn(turns, id, support.message(messages, id, "later"))
      assert sessions.previous_turn(db, third) == Ok(Some(next))
      let assert Ok(later) = sessions.prior_exchanges(db, third)
      assert later.summary == Some("summary")
      assert later.exchanges == [#(one, ["one"], "done")]
    }
    Cancel, False | Reorder, False -> {
      let _ = claim(turns, "two")
      Nil
    }
  }
}

fn claim(turns: sessions.TurnStore, text: String) -> String {
  let assert Ok(sessions.Claimed(turn_id:, question:, ..)) =
    sessions.claim_turn(
      turns,
      support.fresh("worker"),
      3600,
      sessions.without_sandboxes,
    )
  assert question == text
  turn_id
}

pub fn cancel_and_open_both_orders_test() -> Nil {
  competing(Cancel, True)
  competing(Cancel, False)
}

pub fn reorder_and_open_both_orders_test() -> Nil {
  competing(Reorder, True)
  competing(Reorder, False)
}

pub fn reordering_a_subset_keeps_receipts_and_advances_the_summary_by_position_test() -> Nil {
  use turns, messages, db <- support.with_turns
  support.drain(turns, 1)
  let id = support.fresh("queue")
  let send = fn() {
    sessions.accept_message(messages, id, "first", "one", "local")
  }
  assert send() == Ok(sessions.Accepted(1))
  list.each(["two", "three", "four"], fn(text) {
    support.message(messages, id, text)
  })
  assert session_queue.reorder(db, id, [3, 1]) == Ok(Nil)
  assert session_queue.reorder(db, id, [3, 1]) == Ok(Nil)
  assert send() == Ok(sessions.Replayed(1))
  let assert Ok(entries) = sessions.read_session(turns, id)
  assert list.map(entries, fn(entry) { entry.sequence }) == [3, 2, 1, 4]
  assert list.all(entries, fn(entry) { entry.waiting })
  let _ = support.open_turn(turns, id, 3)
  list.each(["three", "two", "one"], fn(text) {
    let turn = claim(turns, text)
    assert sessions.complete_turn(turns, turn, 1, text, "")
      == Ok(sessions.Completed)
  })
  let last = claim(turns, "four")
  let assert Ok(Nil) = {
    use tx <- storage.transaction(db, fn(error) { error })
    let assert Ok(_) = sessions.lock_claim(tx, id, last, 1)
    assert sessions.save_summary(tx, last, "a", 3, "older") == Ok(Nil)
    assert sessions.save_summary(tx, last, "b", 2, "newer") == Ok(Nil)
    assert sessions.save_summary(tx, last, "c", 3, "back")
      == Error(sessions.InvalidSequence)
    Ok(Nil)
  }
  let assert Ok(history) = sessions.prior_exchanges(db, last)
  assert history.summary == Some("newer")
  assert history.said == ["three", "two"]
  assert history.exchanges == [#(1, ["one"], "one")]
}

pub fn cancel_and_poll_both_orders_test() -> Nil {
  use turns, messages, db <- support.with_turns
  support.drain(turns, 1)
  use cancel_first <- list.each([True, False])
  let id = support.fresh("poll")
  let turn = support.claimed_turn(turns, messages, id, "start")
  let sequence = support.message(messages, id, "edit")
  let cancel = fn(conn) {
    let result = session_queue.cancel(conn, id, sequence)
    case cancel_first {
      True -> {
        assert result == Ok(Nil)
      }
      False -> {
        assert result == Error(session_queue.MessageTaken)
      }
    }
  }
  let poll = fn(conn) {
    let assert Ok(Nil) = {
      use tx <- storage.transaction(conn, fn(error) { error })
      let assert Ok(inbox) = sessions.lock_claim(tx, id, turn, 1)
      case cancel_first {
        True -> {
          assert inbox.pending() == Ok([])
        }
        False -> {
          assert inbox.pending() == Ok([#(sequence, "edit")])
          assert inbox.offer() == Ok(Nil)
        }
      }
      Ok(Nil)
    }
    Nil
  }
  case cancel_first {
    True -> {
      race(db, cancel, poll)
      assert sessions.complete_turn(turns, turn, 1, "done", "")
        == Ok(sessions.Completed)
    }
    False -> {
      race(db, poll, cancel)
      assert sessions.complete_turn(turns, turn, 1, "early", "")
        == Ok(sessions.SteeringPending)
      assert sessions.fail_turn(turns, turn, 1, "failed")
        == Ok(sessions.TurnFailed)
    }
  }
}

pub fn mixed_kinds_and_taken_messages_cannot_be_moved_test() -> Nil {
  use turns, messages, db <- support.with_turns
  support.drain(turns, 1)
  let id = support.fresh("mixed")
  let turn = support.claimed_turn(turns, messages, id, "start")
  let correction = support.message(messages, id, "correction")
  let assert Ok(Nil) =
    pog.transaction(db, fn(tx) {
      sessions.wait_claim(tx, turn, 1, Some("2999-01-01T00:00:00Z"))
    })
  let next = support.message(messages, id, "next")
  assert session_queue.reorder(db, id, [next, correction])
    == Error(session_queue.MixedQueue)
  assert session_queue.cancel(db, id, next) == Ok(Nil)
  assert session_queue.reorder(db, id, [next, correction])
    == Error(session_queue.MessageTaken)
}
