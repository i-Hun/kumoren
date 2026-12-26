//// Evidence belongs to the result of one attempt, not to the goal check or a
//// previous attempt. Exercise the board and the engine's actual finish route.

import gleam/json.{type Json}
import gleam/list
import gleam/option.{Some}
import gleam/string
import hub/autonomy
import hub/context.{Context}
import hub/goal_support as goal
import hub/support
import hub/task_evidence
import hub/team_board/shared
import hub/team_board_support.{type World, World} as board
import people
import task_assignments
import tasks

const body = "[evidence-required]\r\nThe export must include totals."

fn create(
  world: World,
  title: String,
  assignee: String,
  description: String,
  plan: List(#(String, Json)),
) -> #(Int, String) {
  board.post(world, board.board_path(world.team), title, [
    #("title", json.string(title)),
    #("body", json.string(description)),
    #("assignee", json.string(assignee)),
    ..plan
  ])
}

fn start(
  world: World,
  id: String,
  title: String,
  revision: Int,
) -> #(support.Turn, String) {
  let assert #(200, _) = board.act(world, id, "start", board.at(revision))
  board.engine_takes(world, title)
}

fn blocked(world: World, id: String) -> Nil {
  let shown = board.read(world, id)
  assert board.text(shown, ["task", "status"]) == "blocked"
  assert board.text(shown, ["task", "block", "reason"]) == "needs_input"
  assert string.contains(
    board.text(shown, ["task", "block", "note"]),
    "Test result:",
  )
  assert board.act(world, id, "accept", board.at(1)).0 == 409
}

pub fn missing_or_unsafe_evidence_blocks_and_can_be_retried_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("Export")
  let assert #(200, card) = create(world, title, "agent", body, [])
  let id = board.text(card, ["task", "id"])
  let #(turn, _) = start(world, id, title, 0)
  goal.finish(
    world,
    turn,
    "I got Test result: green\nTest result: \t\nScreenshot: javascript:alert(1)\nPull request: https://\nScreenshot: https://user@example.org/file\nPull request: https://example.org/pr extra",
    [],
  )
  blocked(world, id)
  let assert #(200, _) = board.act(world, id, "unblock", board.at(1))
  let #(retry, message) = start(world, id, title, 1)
  assert string.contains(message, "Test result:")
  goal.finish(
    world,
    retry,
    "Screenshot: https://files.example.org/export.png",
    [],
  )
  assert board.status(world, id) == "review"
}

pub fn only_stored_evidence_counts_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("Long")
  let assert #(200, card) = create(world, title, "agent", body, [])
  let id = board.text(card, ["task", "id"])
  let #(turn, _) = start(world, id, title, 0)
  board.complete(
    world,
    turn,
    string.repeat("x", 100_000) <> "\nTest result: passed",
  )
  blocked(world, id)
}

pub fn return_requires_feedback_and_the_next_attempt_needs_its_own_evidence_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("Review")
  let assert #(200, card) = create(world, title, "agent", body, [])
  let id = board.text(card, ["task", "id"])
  let #(turn, message) = start(world, id, title, 0)
  let first = "Exported.\nTest result: 7 cases passed"
  goal.finish(world, turn, first, [])
  assert board.status(world, id) == "review"
  let missing = #(422, "{\"error\":\"invalid_note\"}")
  assert board.act(world, id, "send_back", board.at(1)) == missing
  assert board.act(world, id, "send_back", [
      #("note", json.string(" \n\t")),
      ..board.at(1)
    ])
    == missing
  assert board.status(world, id) == "review"
  let note = "Check the negative totals too"
  let back = [#("note", json.string(note)), ..board.at(1)]
  let assert #(200, _) = board.act_as(world, world.bo, id, "send_back", back)
  assert board.status(world, id) == "ready"
  let #(next, question) = start(world, id, title, 1)
  assert string.contains(question, note)
  assert string.contains(question, first)
  list.each([message, question], fn(text) {
    assert string.contains(text, "The export must include totals.")
    assert string.contains(text, "Test result:")
    assert string.contains(text, "Screenshot: https://")
    assert string.contains(text, "Pull request: https://")
  })
  let assert #(200, replay) =
    board.act_as(world, world.bo, id, "send_back", back)
  assert string.contains(replay, "\"replayed\":true")
  goal.finish(
    world,
    next,
    "Pull request: https://git.example.org/team/pull/3",
    [],
  )
  assert board.status(world, id) == "review"
  assert board.act(world, id, "accept", board.at(1)).0 == 409
  let assert #(200, _) = board.act(world, id, "accept", board.at(2))
  let assert #(200, again) = board.act(world, id, "accept", board.at(2))
  assert string.contains(again, "\"replayed\":true")
  let done = board.read(world, id)
  assert board.text(done, ["task", "status"]) == "done"
  assert string.contains(done, "7 cases passed")
  assert string.contains(done, "https://git.example.org/team/pull/3")
}

pub fn a_passing_goal_does_not_replace_evidence_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("Goal")
  let plan =
    json.object([
      #("mode", json.string("goal")),
      #("criterion", json.string(title)),
      goal.command(),
    ])
  let assert #(200, card) =
    create(world, title, "agent", "[evidence-required]", [#("plan", plan)])
  let id = board.text(card, ["task", "id"])
  let #(turn, _) = start(world, id, title, 0)
  goal.finish(world, turn, "Test result: not ready", goal.exited(1, "red"))
  goal.pass(world)
  let #(next, message) = goal.take(world, title)
  goal.finish(world, next, "All done", goal.exited(0, "Test result: green"))
  goal.pass(world)
  goal.pass(world)
  assert goal.verdicts(world, id) == ["failed", "passed"]
  blocked(world, id)
  assert string.contains(message, "Test result:")
  let assert #(200, _) = board.act(world, id, "unblock", board.at(1))
  let #(retry, _) = start(world, id, title, 1)
  goal.finish(
    world,
    retry,
    "Test result: totals match",
    goal.exited(0, "green"),
  )
  goal.pass(world)
  assert board.status(world, id) == "review"
}

pub fn evidence_cannot_be_assigned_out_of_review_test() -> Nil {
  use world <- board.with_world
  let full =
    World(..world, context: Context(..world.context, autonomy: autonomy.Full))
  let refused = #(422, "{\"error\":\"invalid_evidence_review\"}")
  let title = support.fresh("Assignment")
  assert create(full, title, "agent", body, []) == refused
  assert create(world, title, people.local_user.id, body, []) == refused
  let assert #(200, card) = create(world, title, "agent", body, [])
  let id = board.text(card, ["task", "id"])
  assert board.assign(world, id, people.local_user.id, 0) == refused
  assert board.act(world, id, "assign", [#("assignment", json.int(0))])
    == refused
  assert board.assign(full, id, "agent", 0) == refused
  let assert #(200, again) = create(full, title, "agent", body, [])
  assert string.contains(again, "\"replayed\":true")
  let #(turn, _) = start(full, id, title, 0)
  assert board.act(full, id, "finish", board.at(1)).0 == 403
  goal.finish(full, turn, "Test result: passed", [])
  assert board.status(full, id) == "review"
}

pub fn interrupted_creation_waits_for_the_goal_before_claim_test() -> Nil {
  use world <- board.with_world
  let key = support.fresh("Interrupted")
  let id = "task-" <> shared.digest([world.team, people.local_user.id, key])
  let marker = "[evidence-required]"
  // Creation committed the card but stopped before saving its goal.
  let assert Ok(tasks.Applied) =
    tasks.create(
      tasks.postgres(world.db),
      board_id: "team/" <> world.team,
      task_id: id,
      title: key,
      body: marker,
      acceptance: task_assignments.needs_review,
      parents: [],
      assignee: Some("agent"),
    )
  assert board.act(world, id, "start", board.at(0))
    == #(422, "{\"error\":\"invalid_criterion\"}")
  assert board.status(world, id) == "ready"
  assert board.revision(world, id) == 0
  let criterion = "Include negative totals"
  let plan =
    json.object([
      #("mode", json.string("goal")),
      #("criterion", json.string(criterion)),
      goal.command(),
    ])
  let assert #(200, replay) =
    create(world, key, "agent", marker, [#("plan", plan)])
  assert board.text(replay, ["task", "id"]) == id
  let #(turn, message) = start(world, id, key, 0)
  assert string.contains(message, criterion)
  goal.finish(world, turn, "Test result: totals match", goal.exited(0, "green"))
  goal.pass(world)
  assert goal.verdicts(world, id) == ["passed"]
  assert board.status(world, id) == "review"
}

pub fn invalid_links_are_not_evidence_test() -> Nil {
  let invalid = [
    "https://127.0x1/x",
    "https://example.0XAf/x",
    "https://example.0x/x",
    "https://example.0123/x",
    "https://example.org:/x",
    "https://example.org:65536/x",
    "https://user@example.org/x",
    "https://example.org/x more",
    "https://example.org\\x",
    "https://wrong..example.org/x",
  ]
  list.each(invalid, fn(url) {
    assert !task_evidence.present("Screenshot: " <> url) as url
    assert !task_evidence.present("Pull request: " <> url) as url
  })
  assert task_evidence.present("Screenshot: https://0x1.example.org:8443/x")
  assert task_evidence.present("Pull request: https://example.0xteam/x")
}

pub fn a_goal_only_criterion_cannot_be_removed_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("Criteria")
  let empty = "[evidence-required]\n  "
  assert create(world, title, "agent", empty, []).0 == 422
  let plan =
    json.object([
      #("mode", json.string("goal")),
      #("criterion", json.string("The totals must match")),
    ])
  let assert #(200, card) =
    create(world, title, "agent", empty, [#("plan", plan)])
  let id = board.text(card, ["task", "id"])
  assert board.act(world, id, "plan", [
      #("plan", json.object([#("mode", json.string("classic"))])),
      ..board.at(0)
    ])
    == #(422, "{\"error\":\"invalid_criterion\"}")
}

pub fn the_marker_in_prose_does_not_change_existing_tasks_test() -> Nil {
  use world <- board.with_world
  let title = support.fresh("Ordinary")
  let assert #(200, card) =
    create(world, title, "agent", "Explain\n[evidence-required]", [])
  let id = board.text(card, ["task", "id"])
  let #(turn, message) = start(world, id, title, 0)
  assert !string.contains(message, "Test result:")
  goal.finish(world, turn, "Done", [])
  assert board.status(world, id) == "review"
  assert board.act(world, id, "send_back", board.at(1)).0 == 200
}
