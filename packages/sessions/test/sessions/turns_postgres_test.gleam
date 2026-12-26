//// Turns on a real PostgreSQL. `DATABASE_URL` must point at a disposable
//// database with every migration applied; without it the tests fail.

import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import sessions
import sessions/support

type OtherOutcome {
  NotOpened
  NotReplayed
  NotTaken
}

fn opened(
  result: Result(sessions.Opened, sessions.Refusal),
) -> Result(String, OtherOutcome) {
  case result {
    Ok(sessions.Opened(turn_id:)) -> Ok(turn_id)
    Ok(sessions.AlreadyOpen(_)) | Ok(sessions.Queued) | Error(_) ->
      Error(NotOpened)
  }
}

fn replayed(
  result: Result(sessions.Opened, sessions.Refusal),
) -> Result(String, OtherOutcome) {
  case result {
    Ok(sessions.AlreadyOpen(turn_id:)) -> Ok(turn_id)
    Ok(sessions.Opened(_)) | Ok(sessions.Queued) | Error(_) ->
      Error(NotReplayed)
  }
}

fn taken(
  result: Result(sessions.Claim, sessions.Refusal),
) -> Result(String, OtherOutcome) {
  case result {
    Ok(sessions.Claimed(turn_id:, ..)) -> Ok(turn_id)
    Ok(sessions.NothingToClaim) | Error(_) -> Error(NotTaken)
  }
}

fn claimed_turns(
  results: List(Result(sessions.Claim, sessions.Refusal)),
) -> Int {
  list.count(results, fn(result) {
    case result {
      Ok(sessions.Claimed(..)) -> True
      Ok(sessions.NothingToClaim) | Error(_) -> False
    }
  })
}

pub fn one_turn_per_message_test() -> Nil {
  use turns, messages, db <- support.with_turns
  support.drain(turns, 1)
  let session_id = support.fresh("session")
  let sequence = support.message(messages, session_id, "one question")
  let turn_ids = support.ids("turn", 20)
  let jobs =
    list.map(turn_ids, fn(turn_id) {
      fn() {
        sessions.open_turn(
          turns,
          turn_id:,
          session_id:,
          message_sequence: sequence,
        )
      }
    })
  let results = support.at_once(jobs)
  let new_turns = list.filter_map(results, opened)
  let repeated = list.filter_map(results, replayed)
  assert list.length(new_turns) == 1
  assert list.length(repeated) == 19
  let assert [first] = new_turns
  assert list.all(repeated, fn(turn_id) { turn_id == first })
  assert support.kinds(support.events(db, first)) == ["turn.opened"]
}

pub fn open_refusals_test() -> Nil {
  use turns, messages, _ <- support.with_turns
  support.drain(turns, 1)
  let session_id = support.fresh("session")
  let sequence = support.message(messages, session_id, "a question")
  assert sessions.open_turn(
      turns,
      turn_id: support.fresh("turn"),
      session_id:,
      message_sequence: sequence + 5,
    )
    == Error(sessions.UnknownMessage)
  let other_sequence = support.message(messages, session_id, "another question")
  let turn_id = support.open_turn(turns, session_id, sequence)
  assert sessions.open_turn(
      turns,
      turn_id:,
      session_id:,
      message_sequence: other_sequence,
    )
    == Error(sessions.TurnIdReused)
  assert sessions.open_turn(
      turns,
      turn_id: support.fresh("turn"),
      session_id: support.fresh("missing"),
      message_sequence: 1,
    )
    == Error(sessions.UnknownMessage)
}

pub fn concurrent_claims_give_a_turn_to_one_engine_test() -> Nil {
  use turns, messages, _ <- support.with_turns
  support.drain(turns, 1)
  let session_id = support.fresh("session")
  let sequence = support.message(messages, session_id, "the only question")
  let turn_id = support.open_turn(turns, session_id, sequence)
  let jobs =
    support.ids("worker", 20)
    |> list.map(fn(key) {
      fn() { sessions.claim_turn(turns, key, 60, sessions.without_sandboxes) }
    })
  let results = support.at_once(jobs)
  let winners = list.filter_map(results, taken)
  assert list.length(winners) == 1
  let assert [winner] = winners
  assert winner == turn_id
  assert list.count(results, fn(result) {
      result == Ok(sessions.NothingToClaim)
    })
    == 19
  // Five independent sessions and twenty engines: five get one turn each.
  let waiting =
    support.ids("question", 5)
    |> list.map(fn(text) {
      let session_id = support.fresh("session")
      let sequence = support.message(messages, session_id, text)
      support.open_turn(turns, session_id, sequence)
    })
  let jobs =
    support.ids("worker", 20)
    |> list.map(fn(key) {
      fn() { sessions.claim_turn(turns, key, 60, sessions.without_sandboxes) }
    })
  let results = support.at_once(jobs)
  assert claimed_turns(results) == 5
  let winners = list.filter_map(results, taken)
  assert list.length(list.unique(list.sort(winners, string.compare))) == 5
  assert list.all(winners, fn(turn_id) { list.contains(waiting, turn_id) })
}

pub fn oldest_turn_waits_first_test() -> Nil {
  use turns, messages, _ <- support.with_turns
  support.drain(turns, 1)
  let session_id = support.fresh("session")
  let first_sequence = support.message(messages, session_id, "first question")
  let first_turn = support.open_turn(turns, session_id, first_sequence)
  let session_id = support.fresh("session")
  let second_sequence = support.message(messages, session_id, "second question")
  let second_turn = support.open_turn(turns, session_id, second_sequence)
  let assert Ok(sessions.Claimed(turn_id: claimed, question: asked, ..)) =
    sessions.claim_turn(
      turns,
      claim_key: support.fresh("worker"),
      lease_seconds: 60,
      sandboxes: sessions.without_sandboxes,
    )
  assert claimed == first_turn
  assert asked == "first question"
  let assert Ok(sessions.Claimed(turn_id: next, question: next_asked, ..)) =
    sessions.claim_turn(
      turns,
      claim_key: support.fresh("worker"),
      lease_seconds: 60,
      sandboxes: sessions.without_sandboxes,
    )
  assert next == second_turn
  assert next_asked == "second question"
}

pub fn a_repeat_claim_returns_the_same_turn_test() -> Nil {
  use turns, messages, db <- support.with_turns
  support.drain(turns, 1)
  let session_id = support.fresh("session")
  let sequence = support.message(messages, session_id, "one question")
  let turn_id = support.open_turn(turns, session_id, sequence)
  let key = support.fresh("worker")
  let assert Ok(sessions.Claimed(turn_id: claimed, question: asked, ..)) =
    sessions.claim_turn(turns, key, 60, sessions.without_sandboxes)
  assert claimed == turn_id
  assert asked == "one question"
  let assert Ok(sessions.Claimed(turn_id: again, ..)) =
    sessions.claim_turn(turns, key, 60, sessions.without_sandboxes)
  assert again == turn_id
  assert support.kinds(support.events(db, turn_id))
    == ["turn.opened", "turn.claimed"]
  assert sessions.complete_turn(
      turns,
      turn_id:,
      claim_number: 1,
      answer: "done",
      private_draft: "",
    )
    == Ok(sessions.Completed)
  assert sessions.claim_turn(turns, key, 60, sessions.without_sandboxes)
    == Error(sessions.ClaimFinished)
}

pub fn equal_claims_never_take_two_turns_test() -> Nil {
  use turns, messages, db <- support.with_turns
  support.drain(turns, 1)
  let waiting =
    support.ids("question", 20)
    |> list.map(fn(text) {
      let session_id = support.fresh("session")
      let sequence = support.message(messages, session_id, text)
      support.open_turn(turns, session_id, sequence)
    })
  let key = support.fresh("worker")
  let jobs =
    list.repeat(
      fn() { sessions.claim_turn(turns, key, 60, sessions.without_sandboxes) },
      20,
    )
  let results = support.at_once(jobs)
  assert list.all(results, fn(result) {
    taken(result) != Error(NotTaken) || result == Error(sessions.TryAgain)
  })
  let winners = list.filter_map(results, taken)
  assert !list.is_empty(winners)
  let assert [winner, ..] = winners
  assert list.all(winners, fn(turn_id) { turn_id == winner })
  assert list.contains(waiting, winner)
  let claimed_events =
    waiting
    |> list.map(fn(turn_id) {
      support.events(db, turn_id)
      |> list.count(fn(event) { event.event.kind == "turn.claimed" })
    })
    |> list.fold(0, int.add)
  assert claimed_events == 1
}

pub fn previous_turn_is_the_latest_earlier_answer_in_this_session_test() -> Nil {
  use turns, messages, db <- support.with_turns
  support.drain(turns, 1)
  let done = fn(session_id, question) {
    let id = support.claimed_turn(turns, messages, session_id, question)
    assert sessions.complete_turn(turns, id, 1, "answer", "")
      == Ok(sessions.Completed)
    id
  }
  let session_id = support.fresh("session")
  let _ = done(support.fresh("other"), "another session")
  let failed = support.claimed_turn(turns, messages, session_id, "failed")
  assert sessions.fail_turn(turns, failed, 1, "engine_crashed")
    == Ok(sessions.TurnFailed)
  let first = done(session_id, "first answer")
  let second = done(session_id, "second answer")
  let sequence = support.message(messages, session_id, "stopped")
  let stopped = support.open_turn(turns, session_id, sequence)
  assert sessions.stop_turn(turns, session_id, stopped)
    == Ok(sessions.StoppedNow)
  let target = done(session_id, "target")
  let _ = done(session_id, "later")

  assert sessions.previous_turn(db, first) == Ok(None)
  assert sessions.previous_turn(db, target) == Ok(Some(second))
}

pub fn read_session_shows_the_states_test() -> Nil {
  use turns, messages, _ <- support.with_turns
  support.drain(turns, 1)
  let session_id = support.fresh("session")
  let done_turn = support.claimed_turn(turns, messages, session_id, "done")
  assert sessions.complete_turn(
      turns,
      turn_id: done_turn,
      claim_number: 1,
      answer: "the answer",
      private_draft: "the draft",
    )
    == Ok(sessions.Completed)
  let failed_turn = support.claimed_turn(turns, messages, session_id, "failed")
  assert sessions.fail_turn(
      turns,
      turn_id: failed_turn,
      claim_number: 1,
      code: "engine_crashed",
    )
    == Ok(sessions.TurnFailed)
  let running_sequence = support.message(messages, session_id, "running")
  let running_turn = support.open_turn(turns, session_id, running_sequence)
  let without_turn = support.message(messages, session_id, "no turn yet")
  let assert Ok(entries) = sessions.read_session(turns, session_id:)
  assert list.length(entries) == 4
  let assert Ok(first) = support.entry_at(entries, without_turn)
  assert first.turn == None
  assert first.correction == Some(sessions.Unread)
  let assert Ok(second) = support.entry_at(entries, 1)
  let assert Some(sessions.Turn(
    turn_id: second_turn,
    state: sessions.Done(answer: "the answer", private_draft: "the draft"),
  )) = second.turn
  assert second_turn == done_turn
  let assert Ok(third) = support.entry_at(entries, running_sequence)
  let assert Some(sessions.Turn(turn_id: third_turn, state: sessions.Running)) =
    third.turn
  assert third_turn == running_turn
  let assert Ok(fourth) = support.entry_at(entries, 2)
  let assert Some(sessions.Turn(
    turn_id: fourth_turn,
    state: sessions.Failed(code: "engine_crashed"),
  )) = fourth.turn
  assert fourth_turn == failed_turn
  assert sessions.read_session(turns, session_id: support.fresh("missing"))
    == Error(sessions.UnknownSession)
}
