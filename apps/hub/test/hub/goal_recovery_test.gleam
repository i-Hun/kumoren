//// Goals and deferred starts after a race, a refusal or the death of a hub.

import audit
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/option.{Some}
import gleam/string
import gleam/time/timestamp
import hub/action_log_support as log
import hub/context.{Context}
import hub/goal_support as goal
import hub/support
import hub/team_board_support.{type World, World} as board
import models
import people
import rights
import session_queue
import sessions
import tasks

/// The words that only the message of a later cycle has.
const again = "does not meet the goal yet"

pub fn a_starter_who_writes_during_the_judge_is_waited_for_test() -> Nil {
  use world <- board.with_world
  let sends = process.new_subject()
  let inner = goal.judged_by(world, [goal.not_met("more")], sends)
  let #(id, criterion) = goal.started(inner, [])
  let conversation = conversation(inner, id)
  let during = support.fresh("Meanwhile")
  // The starter writes while the judge is asked.
  let provider =
    models.provider(fn(_) {
      board.say(world, conversation, during)
      Ok(models.Answer(
        model: support.model,
        output: json.to_string(
          json.object([
            #("content", json.string(goal.not_met("more"))),
            #("tool_calls", json.preprocessed_array([])),
          ]),
        ),
        input_tokens: 100,
        output_tokens: 10,
        cached_input_tokens: 0,
        cache_write_tokens: 0,
      ))
    })
  let context = Context(..inner.context, provider: Some(provider))
  let talked = World(..inner, context:)
  let #(turn, _) = goal.take(inner, criterion)
  goal.finish(inner, turn, "Draft", [])
  goal.pass(talked)
  let #(theirs, _) = goal.take(inner, during)
  goal.finish(inner, theirs, "Hello", [])
  goal.pass(inner)
  let #(_, message) = goal.take(inner, criterion)
  assert string.contains(message, again)
}

pub fn a_cycle_message_that_a_turn_absorbed_is_sent_again_test() -> Nil {
  use world <- board.with_world
  let #(id, criterion) = goal.started(world, [goal.command()])
  let during = support.fresh("Meanwhile")
  // The starter writes between the last look and the send.
  let talked =
    accepting(world, fn(accept, session_id, key, text, name) {
      case string.contains(text, again) {
        True -> {
          let assert Ok(_) = accept(session_id, key <> "-s", during, name)
          accept(session_id, key, text, name)
        }
        False -> accept(session_id, key, text, name)
      }
    })
  let #(turn, _) = goal.take(world, criterion)
  goal.finish(world, turn, "Done", goal.exited(1, "red"))
  goal.pass(talked)
  let #(theirs, _) = goal.take(world, during)
  read_corrections(world, theirs)
  goal.finish(world, theirs, "Noted", [])
  goal.pass(world)
  goal.pass(world)
  let #(turn, message) = goal.take(world, criterion)
  assert string.contains(message, again)
  let #(_, claimed) = support.claim(world.context, turn.claim_key)
  assert string.contains(claimed, "\"check\":")
  goal.finish(world, turn, "Fixed", goal.exited(0, "green"))
  goal.pass(world)
  assert board.status(world, id) == "review"
}

pub fn a_cancelled_cycle_is_not_sent_again_test() -> Nil {
  use world <- board.with_world
  let #(id, criterion) = goal.started(world, [goal.command()])
  let name = conversation(world, id)
  let assert Ok(session) =
    world.context.conversations.find_team(
      people.local_user.id,
      world.team,
      name,
    )
  let during = support.fresh("Meanwhile")
  let talked =
    accepting(world, fn(accept, session, key, text, sandbox) {
      case string.contains(text, again) {
        True -> {
          let assert Ok(_) = accept(session, key <> "-s", during, sandbox)
          let assert Ok(sent) = accept(session, key, text, sandbox)
          assert session_queue.cancel(world.db, session, sent.sequence)
            == Ok(Nil)
          Ok(sent)
        }
        False -> accept(session, key, text, sandbox)
      }
    })
  let #(turn, _) = goal.take(world, criterion)
  goal.finish(world, turn, "Done", goal.exited(1, "red"))
  goal.pass(talked)
  let #(theirs, _) = goal.take(world, during)
  goal.finish(world, theirs, "Noted", [])
  goal.pass(world)
  assert board.status(world, id) == "blocked"
  assert string.contains(goal.reason(world, id), "cancelled")
  let assert Ok([_, _, cancelled]) =
    sessions.read_session(world.context.turns, session)
  // The same words written by a member are not a retry of the cycle.
  board.say(world, name, cancelled.text)
  let #(copy, _) = goal.take(world, criterion)
  let assert #(200, claim) = support.claim(world.context, copy.claim_key)
  assert !string.contains(claim, "\"check\":")
  goal.finish(world, copy, "Noted", [])
}

pub fn a_half_done_deferred_start_is_finished_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("Half")
  let classic = board.added(world, title, "agent")
  let at = [#("revision", json.int(0)), #("start_at", json.int(1))]
  let assert #(200, _) = board.act(world, classic, "schedule", at)
  let #(status, body) =
    goal.create(world, support.fresh("Criterion"), [goal.command()])
  assert status == 200
  let checked = board.text(body, ["task", "id"])
  let assert #(200, _) = board.act(world, checked, "schedule", at)
  goal.pass(refusing(world, fn(_) { True }))
  assert board.status(world, classic) == "running"
  goal.pass(world)
  goal.pass(world)
  assert goal.messages(world, classic) == 1
  assert goal.messages(world, checked) == 1
  assert string.contains(board.read(world, classic), "\"start_at\":null")
  assert string.contains(board.read(world, classic), "\"start_note\":null")
}

pub fn a_start_that_keeps_failing_says_why_test() -> Nil {
  use world <- board.with_world
  let id = board.added(world, support.fresh("Stuck"), "agent")
  let at = [#("revision", json.int(0)), #("start_at", json.int(1))]
  let assert #(200, _) = board.act(world, id, "schedule", at)
  goal.pass(refusing(world, fn(_) { True }))
  assert string.contains(board.read(world, id), "\"start_note\":\"")
  let assert #(200, _) = board.act(world, id, "cancel", [])
  Nil
}

pub fn a_finish_without_a_check_replaces_a_refused_one_test() -> Nil {
  use world <- board.with_world
  let #(id, criterion) = goal.started(world, [goal.command()])
  let #(turn, _) = goal.take(world, criterion)
  let refused = [
    #("answer", json.string("not an answer")),
    #("private_draft", json.string("")),
    ..goal.exited(0, "green")
  ]
  let assert #(422, _) =
    support.call(world.context, turn, turn.token, "finish", "finish", refused)
  goal.finish(world, turn, "Done", [])
  goal.pass(world)
  assert goal.verdicts(world, id) == ["check_missing"]
  assert board.status(world, id) == "blocked"
}

pub fn a_changed_plan_removes_the_schedule_of_another_member_test() -> Nil {
  use world <- board.with_world
  let id = board.added(world, "Whose money", "agent")
  let at = [#("revision", json.int(0)), #("start_at", json.int(4_000_000_000))]
  let assert #(200, _) = board.act(world, id, "schedule", at)
  let plan = [
    #("revision", json.int(0)),
    #(
      "plan",
      json.object([
        #("mode", json.string("goal")),
        #("criterion", json.string("Mine")),
        goal.command(),
      ]),
    ),
  ]
  let assert #(200, _) = board.act_as(world, world.bo, id, "plan", plan)
  assert string.contains(board.read(world, id), "\"start_at\":null")
}

pub fn a_text_that_the_database_refuses_creates_no_card_test() -> Nil {
  use world <- board.with_world
  let count = fn() {
    let assert #(200, body) = board.get(world, board.board_path(world.team))
    string.length(body)
  }
  let before = count()
  let long = string.repeat("e\u{0301}", 2500)
  assert goal.create(world, long, []).0 == 422
  assert goal.create(world, "a\u{0000}b", []).0 == 422
  let command = [#("check_command", json.string("make\u{0000}"))]
  assert goal.create(world, "Fine", command).0 == 422
  // Past what a column holds.
  let huge = [#("budget_micro", json.int(10_000_000_000_000_000_000))]
  assert goal.create(world, "Fine", huge).0 == 422
  assert count() == before
}

pub fn a_null_character_in_an_output_is_removed_test() -> Nil {
  use world <- board.with_world
  let #(_, criterion) = goal.started(world, [goal.command()])
  let #(turn, _) = goal.take(world, criterion)
  goal.finish(world, turn, "Done", goal.exited(1, "a\u{0000}b"))
  goal.pass(world)
  let #(_, message) = goal.take(world, criterion)
  assert string.contains(message, "ab")
}

/// The hub stops the turn before it blocks the card, so that its death in
/// between leaves nothing that spends.
pub fn an_overdue_turn_is_stopped_before_the_card_is_blocked_test() -> Nil {
  use world <- board.with_world
  let #(id, criterion) =
    goal.started(world, [goal.command(), #("deadline", json.int(1))])
  let #(turn, _) = goal.take(world, criterion)
  process.sleep(1100)
  // An entry without a person is refused, and the block rolls back with it.
  let broken =
    Context(..world.context, board_store: fn(_) {
      tasks.postgres_recorded(world.db, audit.Person(""))
    })
  goal.pass(World(..world, context: broken))
  let assert #(409, stopped) =
    support.call(world.context, turn, turn.token, "renew", "renew", [])
  assert string.contains(stopped, "turn_stopped")
  let assert #(200, _) =
    support.call(world.context, turn, turn.token, "stopped", "stopped", [])
  assert board.status(world, id) == "blocked"
}

/// The same after a hub that died between the stop and the block.
pub fn a_stopped_overdue_turn_blocks_the_card_test() -> Nil {
  use world <- board.with_world
  let #(id, criterion) =
    goal.started(world, [goal.command(), #("deadline", json.int(1))])
  let #(turn, _) = goal.take(world, criterion)
  let assert Ok(session_id) =
    rights.find_team_session(
      rights.postgres(world.db),
      person: people.local_user.id,
      team: world.team,
      name: conversation(world, id),
    )
  let assert Ok(_) =
    sessions.stop_turn(world.context.turns, session_id:, turn_id: turn.id)
  let assert #(200, _) =
    support.call(world.context, turn, turn.token, "stopped", "stopped", [])
  assert board.status(world, id) == "blocked"
  assert string.contains(goal.reason(world, id), "deadline")
}

pub fn a_refused_cycle_message_still_honours_the_deadline_test() -> Nil {
  use world <- board.with_world
  let #(now, _) =
    timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
  let #(id, criterion) =
    goal.started(world, [goal.command(), #("deadline", json.int(now + 3))])
  let refused = refusing(world, string.contains(_, again))
  let #(turn, _) = goal.take(world, criterion)
  goal.finish(world, turn, "Done", goal.exited(1, "red"))
  goal.pass(refused)
  assert board.status(world, id) == "running"
  process.sleep(3100)
  goal.pass(refused)
  assert board.status(world, id) == "blocked"
  assert string.contains(goal.reason(world, id), "deadline")
}

pub fn the_judge_is_in_the_action_log_test() -> Nil {
  use world <- board.with_world
  let sends = process.new_subject()
  let world = goal.judged_by(world, [goal.met()], sends)
  let #(_, criterion) = goal.started(world, [])
  let #(turn, _) = goal.take(world, criterion)
  goal.finish(world, turn, "Done", [])
  let mark = log.mark(world.db)
  goal.pass(world)
  assert list.length(log.targeting(
      log.named(log.after(world.db, mark), "model.request"),
      "turn/" <> turn.id,
    ))
    == 1
}

pub fn a_refused_judge_is_named_by_a_code_test() -> Nil {
  use world <- board.with_world
  let refusing =
    models.provider(fn(_) {
      Error(models.Interrupted(models.Refused(400, models.NotAsked)))
    })
  let context = Context(..world.context, provider: Some(refusing))
  let world = World(..world, context:)
  let #(id, criterion) = goal.started(world, [])
  let #(turn, _) = goal.take(world, criterion)
  goal.finish(world, turn, "Done", [])
  goal.pass(world)
  assert goal.reason(world, id) == "goal: the judge failed: outcome_unknown"
}

/// The task conversation of the first attempt.
fn conversation(world: World, task: String) -> String {
  let assert Ok(name) =
    json.parse(
      board.read(world, task),
      decode.at(["run", "conversation"], decode.string),
    )
  name
}

/// A hub that accepts messages as `send` does, given the real one.
fn accepting(
  world: World,
  send: fn(context.AcceptMessage, String, String, String, String) ->
    Result(sessions.Receipt, sessions.Refusal),
) -> World {
  let accept = world.context.accept_message
  let context =
    Context(..world.context, accept_message: fn(session_id, key, text, name) {
      send(accept, session_id, key, text, name)
    })
  World(..world, context:)
}

/// A hub that does not get these messages into the inbox.
fn refusing(world: World, which: fn(String) -> Bool) -> World {
  accepting(world, fn(accept, session_id, key, text, name) {
    case which(text) {
      True -> Error(sessions.TryAgain)
      False -> accept(session_id, key, text, name)
    }
  })
}

/// The engine reads what was written into its turn, as before it finishes.
fn read_corrections(world: World, turn: support.Turn) -> Nil {
  let item = {
    use sequence <- decode.field("sequence", decode.int)
    use text <- decode.field("text", decode.string)
    decode.success(
      json.object([
        #("kind", json.string("user")),
        #("sequence", json.int(sequence)),
        #("text", json.string(text)),
      ]),
    )
  }
  let assert #(200, body) =
    support.call(world.context, turn, turn.token, "steering", "steering", [])
  let assert Ok(events) =
    json.parse(body, decode.at(["messages"], decode.list(item)))
  let assert #(200, _) =
    support.call(world.context, turn, turn.token, "events", "corrections", [
      #("events", json.preprocessed_array(events)),
    ])
  Nil
}
