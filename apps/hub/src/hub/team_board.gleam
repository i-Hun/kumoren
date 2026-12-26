//// The task board of a team, for its current members. Anybody else gets the
//// answer for a team that is not there.
////
//// The agent has no route to this board. `team_board/settle` brings a task whose turn
//// is done to review, where a person accepts it, or with full autonomy to its end.

import audit
import gleam/bool
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/access
import hub/context.{type Context}
import hub/conversation_activity
import hub/reply
import hub/task_answer
import hub/task_evidence as evidence
import hub/team_board/action
import hub/team_board/plan_body
import hub/team_board/settle
import hub/team_board/shared.{type Board, type Problem}
import hub/team_board/view
import hub/turn_access
import people.{type Person}
import rights
import sessions
import storage
import task_goals
import tasks
import wisp.{type Request, type Response}

pub fn list(context: Context, person: Person, team: String) -> Response {
  use <- access.require_member(context, person, team)
  let board = shared.new(context, team, audit.Person(person.id))
  let found = {
    use before <- result.try(all(board))
    let turns =
      list.map(before, fn(task) {
        #(task.task_id, settle.task(context, team, task))
      })
    use waiting <- result.try(waiting_for_person(context, turns))
    use tasks <- result.map(all(board))
    #(tasks, waiting)
  }
  case found {
    Ok(#(found, waiting)) -> {
      let listed = fn(task: tasks.Task) {
        view.listed(task, asked(waiting, task.task_id))
      }
      reply.ok([#("tasks", json.array(found, listed))], 200)
    }
    Error(problem) -> refused(problem)
  }
}

fn all(board: Board) -> Result(List(tasks.Task), Problem) {
  tasks.list(board.store, board_id: shared.id(board)) |> shared.refusable
}

/// By task id what the tasks whose turn waits for a person ask, of each task and
/// the turn that settling it read.
fn waiting_for_person(
  context: Context,
  turns: List(#(String, Option(sessions.Turn))),
) -> Result(Dict(String, conversation_activity.Ask), Problem) {
  let paused =
    list.filter_map(turns, fn(found) {
      case found.1 {
        Some(sessions.Turn(turn_id:, state:)) ->
          case state {
            sessions.Waiting -> Ok(#(found.0, turn_id))
            sessions.Running
            | sessions.Stopping
            | sessions.Stopped
            | sessions.Done(..)
            | sessions.Failed(..) -> Error(Nil)
          }
        None -> Error(Nil)
      }
    })
  use asking <- result.map(
    conversation_activity.asking(context, list.map(paused, fn(turn) { turn.1 }))
    |> result.map_error(fn(failure) {
      shared.Refused(case failure {
        storage.Unavailable -> tasks.TryAgain
        storage.Constraint(name:) -> tasks.Failed("constraint " <> name)
        storage.Defect(detail:) -> tasks.Failed(detail)
      })
    }),
  )
  list.filter_map(paused, fn(turn) {
    dict.get(asking, turn.1) |> result.map(fn(ask) { #(turn.0, ask) })
  })
  |> dict.from_list
}

fn asked(
  waiting: Dict(String, conversation_activity.Ask),
  task_id: String,
) -> Option(conversation_activity.Ask) {
  dict.get(waiting, task_id) |> option.from_result
}

type New {
  New(
    title: String,
    body: String,
    assignee: Option(String),
    waits_for: List(String),
    plan: Option(Option(task_goals.Goal)),
  )
}

fn new_task() -> decode.Decoder(New) {
  use title <- decode.field("title", decode.string)
  use body <- decode.optional_field("body", "", decode.string)
  use assignee <- decode.optional_field(
    "assignee",
    None,
    decode.optional(decode.string),
  )
  use waits_for <- decode.optional_field(
    "waits_for",
    [],
    decode.list(decode.string),
  )
  use plan <- plan_body.field()
  decode.success(New(title:, body:, assignee:, waits_for:, plan:))
}

pub fn create(
  request: Request,
  context: Context,
  person: Person,
  team: String,
) -> Response {
  use <- access.require_member(context, person, team)
  use key <- turn_access.require_key(request)
  use body <- wisp.require_json(request)
  case decode.run(body, new_task()) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(wanted) -> {
      let board = shared.new(context, team, audit.Person(person.id))
      let task_id = "task-" <> shared.digest([team, person.id, key])
      case add(board, task_id, wanted) {
        Ok(repeat) -> changed(board, task_id, repeat)
        Error(problem) -> refused(problem)
      }
    }
  }
}

/// A repeat finds its task also when the assignee has left the team or was
/// changed since.
fn add(
  board: Board,
  task_id: String,
  wanted: New,
) -> Result(tasks.Outcome, Problem) {
  use <- bool.guard(
    string.trim(wanted.title) == "",
    Error(shared.Refused(tasks.Invalid("title"))),
  )
  use _ <- result.try(case wanted.plan {
    None -> Ok(Nil)
    Some(goal) -> {
      use <- bool.guard(
        wanted.assignee != Some(shared.agent),
        Error(shared.Refused(tasks.Invalid("plan"))),
      )
      case goal {
        Some(goal) -> task_goals.check_goal(goal) |> shared.refusable
        None -> Ok(Nil)
      }
    }
  })
  let acceptance = shared.acceptance(board, wanted.assignee)
  use acceptance <- result.try(case shared.get(board, task_id) {
    Ok(task) -> {
      // A retry after an autonomy change keeps the original review requirement.
      case evidence.required(task.body) {
        True -> Ok(task.acceptance)
        False -> Ok(acceptance)
      }
    }
    Error(problem) -> {
      use <- bool.guard(
        problem != shared.Refused(tasks.UnknownTask),
        Error(problem),
      )
      use _ <- result.try(
        evidence.check_review(wanted.body, acceptance) |> shared.refusable,
      )
      use _ <- result.try(
        evidence.check_criteria(
          wanted.body,
          option.flatten(wanted.plan) != None,
        )
        |> shared.refusable,
      )
      action.check_assignee(board, wanted.assignee)
      |> result.replace(acceptance)
    }
  })
  tasks.create(
    board.store,
    board_id: shared.id(board),
    task_id:,
    title: wanted.title,
    body: wanted.body,
    acceptance:,
    parents: wanted.waits_for,
    assignee: wanted.assignee,
  )
  |> shared.refusable
  |> result.try(fn(outcome) {
    plan_new(board, task_id, wanted.plan, outcome) |> result.replace(outcome)
  })
}

/// A repeat writes the plan only if the first call did not, and only while the
/// card has not started.
fn plan_new(
  board: Board,
  task_id: String,
  plan: Option(Option(task_goals.Goal)),
  outcome: tasks.Outcome,
) -> Result(Nil, Problem) {
  let goals = shared.goals(board.context)
  case plan {
    Some(Some(goal)) -> {
      use now <- result.try(task_goals.plan(goals, task_id) |> shared.refusable)
      use <- bool.guard(outcome == tasks.Repeated && now.goal != None, Ok(Nil))
      case task_goals.set_goal(goals, task_id, Some(goal)) {
        Error(tasks.NotAllowed) if outcome == tasks.Repeated -> Ok(Nil)
        Ok(Nil) -> Ok(Nil)
        Error(tasks.NotAllowed as refusal)
        | Error(tasks.Invalid(..) as refusal)
        | Error(tasks.UnknownTask as refusal)
        | Error(tasks.IdReused as refusal)
        | Error(tasks.Cycle as refusal)
        | Error(tasks.StaleClaim as refusal)
        | Error(tasks.ClaimKeyReused as refusal)
        | Error(tasks.TryAgain as refusal)
        | Error(tasks.Failed(..) as refusal) -> Error(shared.Refused(refusal))
      }
    }
    Some(None) | None -> Ok(Nil)
  }
}

fn changed(board: Board, task_id: String, outcome: tasks.Outcome) -> Response {
  let effect = case outcome {
    tasks.Applied -> reply.Applied
    tasks.Repeated -> reply.Replayed
  }
  case shared.get(board, task_id) {
    Ok(task) ->
      reply.ok([#("task", view.full(task)), reply.replayed(effect)], 200)
    Error(problem) -> refused(problem)
  }
}

pub fn read(
  context: Context,
  person: Person,
  team: String,
  task_id: String,
) -> Response {
  use <- access.require_member(context, person, team)
  let board = shared.new(context, team, audit.Person(person.id))
  case shown(board, task_id) {
    Ok(fields) -> reply.ok(fields, 200)
    Error(problem) -> refused(problem)
  }
}

fn shown(
  board: Board,
  task_id: String,
) -> Result(List(#(String, json.Json)), Problem) {
  use before <- result.try(shared.get(board, task_id))
  let settled = settle.task(board.context, board.team, before)
  use waiting <- result.try(
    waiting_for_person(board.context, [#(task_id, settled)]),
  )
  use task <- result.try(shared.get(board, task_id))
  use attempts <- result.try(shared.attempts(board, task_id))
  use run <- result.try(case shared.latest_run(attempts) {
    None -> Ok(None)
    Some(#(person, origin)) -> {
      use found <- result.map(shared.turn(board, person, origin, task_id))
      option.map(found, fn(found) {
        #(person, shared.conversation_name(origin, task_id), found.1)
      })
    }
  })
  use goal <- result.map(view.goal(board, task))
  [
    #("task", view.shown(task, asked(waiting, task_id))),
    #("attempts", json.array(attempts, view.attempt)),
    #("run", view.run(run)),
    ..goal
  ]
}

fn wanted() -> decode.Decoder(action.Wanted) {
  let text = fn(name, next) {
    decode.optional_field(name, None, decode.optional(decode.string), next)
  }
  let number = fn(name, next) {
    decode.optional_field(name, None, decode.optional(decode.int), next)
  }
  use action <- decode.field("action", decode.string)
  use revision <- number("revision")
  use assignment <- number("assignment")
  use assignee <- text("assignee")
  use result <- text("result")
  use note <- text("note")
  use waits_for <- decode.optional_field(
    "waits_for",
    [],
    decode.list(decode.string),
  )
  use plan <- plan_body.field()
  use start_at <- number("start_at")
  decode.success(action.Wanted(
    action:,
    revision:,
    assignee:,
    assignment:,
    result:,
    note:,
    waits_for:,
    plan:,
    start_at:,
  ))
}

pub fn act(
  request: Request,
  context: Context,
  person: Person,
  team: String,
  task_id: String,
) -> Response {
  use <- access.require_member(context, person, team)
  use _ <- turn_access.require_key(request)
  use body <- wisp.require_json(request)
  case decode.run(body, wanted()) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(wanted) -> {
      let board = shared.new(context, team, audit.Person(person.id))
      let done = {
        use before <- result.try(shared.get(board, task_id))
        let _turn = settle.task(context, team, before)
        use task <- result.try(shared.get(board, task_id))
        action.run(board, person.id, task, wanted)
      }
      case done {
        Ok(repeat) -> changed(board, task_id, repeat)
        Error(problem) -> refused(problem)
      }
    }
  }
}

fn refused(problem: Problem) -> Response {
  case problem {
    shared.NotAssignee -> reply.problem("not_assignee", 403)
    shared.NoSandbox -> reply.problem("no_sandbox", 409)
    shared.ConversationUsed -> reply.problem("task_conversation_used", 409)
    shared.Turn(refusal) -> reply.refuse(refusal)
    shared.Members(refusal) ->
      case refusal == rights.TryAgain {
        True -> reply.problem("try_again", 503)
        False -> reply.defect("rights: " <> string.inspect(refusal))
      }
    shared.Refused(refusal) -> task_answer.refused(refusal)
  }
}
