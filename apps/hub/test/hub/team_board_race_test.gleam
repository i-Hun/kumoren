//// The board against what happens at the same time: cycles, Stop, cancel, a
//// failed turn, a crash between claim and message and a lease that ran out.

import audit
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/option
import gleam/string
import hub/action_log_support as log
import hub/context.{Context}
import hub/goal_support as goal
import hub/openapi_broken as broken
import hub/split_guard
import hub/support
import hub/team_board/settle
import hub/team_board/shared
import hub/team_board_support.{type World, World} as board
import people
import rights
import session_queue
import sessions
import task_goals
import tasks

pub fn links_make_no_cycle_test() -> Nil {
  use world <- board.with_world
  let first = board.added(world, "First", "agent")
  let second = board.added(world, "Second", "agent")
  let waits = fn(id) { [#("waits_for", json.array([id], json.string))] }
  let assert #(200, linked) = board.act(world, second, "link", waits(first))
  assert board.text(linked, ["task", "status"]) == "todo"
  assert board.act(world, first, "link", waits(second))
    == #(409, "{\"error\":\"cycle\"}")
  assert board.status(world, first) == "ready"
  assert board.act(world, second, "start", board.at(0))
    == #(409, "{\"error\":\"not_allowed\"}")
  let assert #(200, _) = board.act(world, first, "cancel", [])
  assert board.status(world, second) == "ready"
  assert board.status(world, first) == "cancelled"
}

pub fn a_cancelled_task_leaves_no_live_turn_test() -> Nil {
  use world <- board.with_world
  let id = board.added(world, "Cancel me", "agent")
  let assert #(200, _) = board.act(world, id, "start", board.at(0))
  let name = board.text(board.read(world, id), ["run", "conversation"])
  let assert #(200, _) = board.act(world, id, "cancel", [])
  let assert #(200, _) = board.act(world, id, "cancel", [])
  let assert [sessions.Turn(state: sessions.Stopped, ..)] =
    board.turns(world, people.local_user.id, name)
  assert board.act(world, id, "start", board.at(1))
    == #(409, "{\"error\":\"not_allowed\"}")
}

pub fn a_cancel_during_the_start_stops_the_turn_test() -> Nil {
  use world <- board.with_world
  let id = board.added(world, "Race", "agent")
  let accept = world.context.accept_message
  let cancelled_first = fn(session, key, message, sandbox) {
    let assert Ok(_) =
      tasks.cancel(
        world.context.tasks,
        board_id: "team/" <> world.team,
        task_id: id,
      )
    accept(session, key, message, sandbox)
  }
  let racing =
    World(
      ..world,
      context: Context(..world.context, accept_message: cancelled_first),
    )
  let assert #(200, started) = board.act(racing, id, "start", board.at(0))
  assert board.text(started, ["task", "status"]) == "cancelled"
  let assert [sessions.Turn(state: sessions.Stopped, ..)] =
    board.turns(world, people.local_user.id, shared.conversation_name(1, id))
  Nil
}

pub fn stop_releases_and_failure_blocks_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("Stop")
  let id = board.added(world, title, "agent")
  let assert #(200, _) = board.act(world, id, "start", board.at(0))
  assert board.act(world, id, "release", board.at(1))
    == #(409, "{\"error\":\"not_allowed\"}")
  let before = log.mark(world.db)
  let assert #(200, stopped) = board.act(world, id, "stop", board.at(1))
  assert list.any(log.who(log.after(world.db, before)), fn(entry) {
    entry.0 == "task.stop" && entry.1 == audit.Person(people.local_user.id)
  })
  assert board.text(stopped, ["task", "status"]) == "ready"
  let assert #(200, again) = board.act(world, id, "stop", board.at(1))
  assert string.contains(again, "\"replayed\":true")
  let assert #(200, _) = board.act(world, id, "start", board.at(1))
  let #(turn, _) = board.engine_takes(world, title)
  let assert Ok(_) =
    sessions.fail_turn(
      world.context.turns,
      turn_id: turn.id,
      claim_number: 1,
      code: "engine_died",
    )
  let blocked = board.read(world, id)
  assert board.text(blocked, ["task", "status"]) == "blocked"
  assert board.text(blocked, ["task", "block", "reason"]) == "transient"
  assert board.text(blocked, ["task", "block", "note"]) == "engine_died"
  let assert #(200, _) = board.act(world, id, "unblock", board.at(2))
  assert board.status(world, id) == "ready"
}

pub fn a_repeated_start_completes_an_interrupted_one_test() -> Nil {
  use world <- board.with_world
  let id = board.added(world, "Interrupted", "agent")
  let away =
    World(
      ..world,
      context: broken.accept_fails(world.context, sessions.TryAgain),
    )
  let assert #(503, _) = board.act(away, id, "start", board.at(0))
  assert board.status(world, id) == "running"
  let assert #(200, _) = board.act(world, id, "start", board.at(0))
  let assert [sessions.Turn(state: sessions.Running, ..)] =
    board.turns(world, people.local_user.id, shared.conversation_name(1, id))
  assert board.revision(world, id) == 1
  let released = board.added(world, "Given up", "agent")
  let assert #(503, _) = board.act(away, released, "start", board.at(0))
  let assert #(200, given_up) =
    board.act(world, released, "release", board.at(1))
  assert board.text(given_up, ["task", "status"]) == "ready"
}

/// The third look for the conversation is the one of the release: it finds none,
/// and the start opens its turn before the release is written.
pub fn a_stop_during_a_start_leaves_no_live_turn_test() -> Nil {
  use world <- board.with_world
  let id = board.added(world, "Interleaved", "agent")
  let away =
    World(
      ..world,
      context: broken.accept_fails(world.context, sessions.TryAgain),
    )
  let assert #(503, _) = board.act(away, id, "start", board.at(0))
  let calls = process.new_subject()
  list.each([1, 2, 3], process.send(calls, _))
  let find_team = fn(person, team, name) {
    case process.receive(calls, within: 0) {
      Ok(3) -> {
        let assert #(200, _) = board.act(world, id, "start", board.at(0))
        Error(rights.NotFound)
      }
      _ -> world.context.conversations.find_team(person, team, name)
    }
  }
  let conversations =
    context.Conversations(..world.context.conversations, find_team:)
  let racing = World(..world, context: Context(..world.context, conversations:))
  let assert #(200, stopped) = board.act(racing, id, "stop", board.at(1))
  assert process.receive(calls, within: 0) == Error(Nil)
  assert board.text(stopped, ["task", "status"]) == "ready"
  let assert [sessions.Turn(state: sessions.Stopped, ..)] =
    board.turns(world, people.local_user.id, shared.conversation_name(1, id))
  Nil
}

const used = #(409, "{\"error\":\"task_conversation_used\"}")

pub fn a_message_moved_ahead_of_the_opening_is_not_the_card_turn_test() -> Nil {
  use world <- board.with_world
  let assert #(200, created) =
    goal.create(world, support.fresh("Criterion"), [goal.command()])
  let id = board.text(created, ["task", "id"])
  let store = sessions.postgres(world.db)
  // The start lost its receipt while the opening was still waiting.
  let interrupted = fn(session, key, text, sandbox) {
    let assert Ok(_) =
      sessions.accept_message(store, session, key, text, sandbox)
    let assert Ok(_) = sessions.bind_model(world.db, session, support.model)
    Error(sessions.TryAgain)
  }
  let racing =
    World(
      ..world,
      context: Context(..world.context, accept_message: interrupted),
    )
  let assert #(503, _) = board.act(racing, id, "start", board.at(0))
  let person = people.local_user.id
  let name = shared.conversation_name(1, id)
  let assert Ok(session) =
    world.context.conversations.find_team(person, world.team, name)
  let assert Ok(_) =
    sessions.accept_message(
      store,
      session,
      "mine",
      "My work",
      sessions.per_turn_sandbox,
    )
  assert session_queue.reorder(world.db, session, [2, 1]) == Ok(Nil)

  goal.pass(world)
  let assert Ok(option.Some(#(_, option.Some(sequence)))) =
    task_goals.latest_in(shared.goals(world.context), session)
  assert sequence == 1
  let assert #(200, _) = board.act(world, id, "start", board.at(0))
  let team = shared.new(world.context, world.team, audit.Engine)
  assert shared.turn(team, person, 1, id) == Ok(option.None)
  let assert [other] = board.turns(world, person, name)
  let assert Ok(sessions.StoppedNow) =
    sessions.stop_turn(world.context.turns, session, other.turn_id)
  let assert [_, opening] = board.turns(world, person, name)
  assert shared.turn(team, person, 1, id)
    == Ok(option.Some(#(session, opening)))
}

pub fn a_cancelled_opening_cannot_hand_the_task_to_a_later_turn_test() -> Nil {
  use world <- board.with_world
  let id = board.added(world, "Withdrawn", "agent")
  let cancelled = fn(session, key, text, sandbox) {
    let assert Ok(receipt) =
      sessions.accept_message(
        sessions.postgres(world.db),
        session,
        key,
        text,
        sandbox,
      )
    assert session_queue.cancel(world.db, session, receipt.sequence) == Ok(Nil)
    Ok(receipt)
  }
  let racing =
    World(..world, context: Context(..world.context, accept_message: cancelled))
  assert board.act(racing, id, "start", board.at(0)) == used
  assert board.status(world, id) == "ready"
  let person = people.local_user.id
  let name = shared.conversation_name(1, id)
  let assert Ok(session) =
    world.context.conversations.find_team(person, world.team, name)
  let assert Ok(_) =
    sessions.accept_message(
      sessions.postgres(world.db),
      session,
      "later",
      "My own work",
      sessions.per_turn_sandbox,
    )
  let assert Ok(sessions.Opened(_)) =
    sessions.open_turn(world.context.turns, support.fresh("turn"), session, 2)
  let board = shared.new(world.context, world.team, audit.Engine)
  assert shared.turn(board, person, 1, id) == Ok(option.None)
  assert split_guard.first_turn(world.context, session) == Ok(option.None)
}

pub fn a_conversation_used_before_the_start_gives_no_result_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("Forged")
  let id = board.added(world, title, "agent")
  let name = shared.conversation_name(1, id)
  board.say(world, name, support.fresh("forged"))
  assert board.act(world, id, "start", board.at(0)) == used
  assert board.status(world, id) == "ready"
  assert board.revision(world, id) == 1
  let assert [sessions.Turn(state: sessions.Stopped, ..)] =
    board.turns(world, people.local_user.id, name)
  let assert #(200, _) = board.act(world, id, "start", board.at(1))
  let #(turn, _) = board.engine_takes(world, title)
  board.complete(world, turn, "Real result")
  let shown = board.read(world, id)
  assert board.text(shown, ["task", "status"]) == "review"
  assert string.contains(shown, "\"result\":\"Real result\"")
}

pub fn a_message_that_overtakes_the_start_gives_no_result_test() -> Nil {
  use world <- board.with_world
  let id = board.added(world, "Overtaken", "agent")
  let name = shared.conversation_name(1, id)
  let accept = world.context.accept_message
  let overtaken = fn(session, key, message, sandbox) {
    board.say(world, name, support.fresh("forged"))
    accept(session, key, message, sandbox)
  }
  let racing =
    World(..world, context: Context(..world.context, accept_message: overtaken))
  assert board.act(racing, id, "start", board.at(0)) == used
  assert board.status(world, id) == "ready"
  // Neither the message of the starter nor the one of the board works on.
  assert list.all(board.turns(world, people.local_user.id, name), fn(turn) {
    turn.state == sessions.Stopped
  })
}

pub fn a_stop_of_an_older_attempt_is_refused_test() -> Nil {
  use world <- board.with_world
  let id = board.added(world, "Twice", "agent")
  let assert #(200, _) = board.act(world, id, "start", board.at(0))
  let assert #(200, _) = board.act(world, id, "stop", board.at(1))
  let assert #(200, _) = board.act(world, id, "start", board.at(1))
  assert board.act(world, id, "stop", board.at(1))
    == #(409, "{\"error\":\"stale_claim\"}")
  assert board.status(world, id) == "running"
}

pub fn a_later_message_does_not_change_the_result_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("First")
  let id = board.added(world, title, "agent")
  let assert #(200, _) = board.act(world, id, "start", board.at(0))
  let #(turn, _) = board.engine_takes(world, title)
  board.complete(world, turn, "The result")
  let more = support.fresh("more")
  board.say(world, shared.conversation_name(1, id), more)
  let #(later, _) = board.engine_takes(world, more)
  board.complete(world, later, "Something else")
  let shown = board.read(world, id)
  assert board.text(shown, ["task", "status"]) == "review"
  assert string.contains(shown, "\"result\":\"The result\"")
  assert !string.contains(shown, "Something else")
  assert board.text(shown, ["run", "turn_id"]) == turn.id
}

pub fn stop_and_cancel_leave_a_later_turn_alone_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("First")
  let id = board.added(world, title, "agent")
  let assert #(200, _) = board.act(world, id, "start", board.at(0))
  let #(turn, _) = board.engine_takes(world, title)
  board.complete(world, turn, "The result")
  let name = shared.conversation_name(1, id)
  board.say(world, name, support.fresh("more"))
  assert board.act(world, id, "stop", board.at(1))
    == #(409, "{\"error\":\"not_allowed\"}")
  let assert #(200, _) = board.act(world, id, "cancel", [])
  let assert [
    sessions.Turn(state: sessions.Done(..), ..),
    sessions.Turn(state: sessions.Running, ..),
  ] = board.turns(world, people.local_user.id, name)
  Nil
}

pub fn a_run_is_settled_when_nobody_looks_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("Unwatched")
  let id = board.added(world, title, "agent")
  let assert #(200, _) = board.act(world, id, "start", board.at(0))
  let #(turn, _) = board.engine_takes(world, title)
  board.complete(world, turn, "Ready")
  settle.pass(world.context)
  let assert Ok(found) =
    tasks.get(world.context.tasks, board_id: "team/" <> world.team, task_id: id)
  assert found.status == tasks.Review
}

/// An attempt with a lease of one second, and its message.
fn short_attempt(world: World, id: String, message: String) -> Nil {
  let assert Ok(_) =
    tasks.claim(
      world.context.tasks,
      board_id: "team/" <> world.team,
      task_id: id,
      worker_id: "agent/" <> people.local_user.id,
      claim_key: support.fresh("short"),
      ttl_seconds: 1,
      assignee: option.Some("agent"),
    )
  let assert Ok(session) =
    rights.open_team_session(
      rights.postgres(world.db),
      person: people.local_user.id,
      team: world.team,
      name: shared.conversation_name(1, id),
      new_id: support.fresh("s"),
    )
  let assert Ok(_) =
    world.context.accept_message(session, "r", message, ":turn")
  process.sleep(1100)
}

pub fn an_expired_lease_starts_no_second_turn_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("Slow")
  let id = board.added(world, title, "agent")
  short_attempt(world, id, title)
  assert board.act(world, id, "start", board.at(1))
    == #(409, "{\"error\":\"not_allowed\"}")
  assert board.revision(world, id) == 1
  // Its result is not lost: the attempt is claimed again to finish it.
  let #(turn, _) = board.engine_takes(world, title)
  board.complete(world, turn, "Late result")
  let shown = board.read(world, id)
  assert board.text(shown, ["task", "status"]) == "review"
  assert string.contains(shown, "\"result\":\"Late result\"")
  assert board.revision(world, id) == 2
  assert board.text(shown, ["run", "turn_id"]) == turn.id
  let assert #(200, _) = board.act(world, id, "accept", board.at(2))
  Nil
}
