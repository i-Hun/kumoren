//// The actions of a member on one task. Every one is safe to send again: it
//// names the attempt or the assignment that the member saw.

import audit
import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/record
import hub/task_evidence as evidence
import hub/team_board/planning
import hub/team_board/settle
import hub/team_board/shared.{type Board, type Problem}
import hub/team_board/start
import rights
import task_assignments
import task_goals
import tasks

pub type Wanted {
  Wanted(
    action: String,
    revision: Option(Int),
    assignee: Option(String),
    assignment: Option(Int),
    result: Option(String),
    note: Option(String),
    waits_for: List(String),
    /// `Some(None)` asks for a classic card.
    plan: Option(Option(task_goals.Goal)),
    start_at: Option(Int),
  )
}

/// Whether the call was a repeat that changed nothing.
pub fn run(
  board: Board,
  person_id: String,
  task: tasks.Task,
  wanted: Wanted,
) -> Result(tasks.Outcome, Problem) {
  let task_id = task.task_id
  let board_id = shared.id(board)
  let seen = fn(next: fn(Int) -> Result(tasks.Outcome, Problem)) {
    case wanted.revision {
      Some(revision) -> next(revision)
      None -> Error(shared.Refused(tasks.Invalid("revision")))
    }
  }
  case wanted.action {
    "assign" -> {
      use repeat <- result.try(assign(
        board,
        task,
        wanted.assignee,
        wanted.assignment,
      ))
      case repeat {
        tasks.Repeated -> Ok(tasks.Repeated)
        tasks.Applied ->
          planning.unschedule(board, task_id) |> result.replace(tasks.Applied)
      }
    }
    "start" ->
      seen(fn(revision) {
        use repeat <- result.try(start.run(board, person_id, task, revision))
        planning.unschedule(board, task_id) |> result.replace(repeat)
      })
    "plan" -> seen(planning.plan(board, task, _, wanted.plan))
    "schedule" ->
      seen(planning.schedule(board, person_id, task, _, wanted.start_at))
    "finish" -> seen(finish(board, person_id, task, _, wanted.result))
    "release" -> seen(release(board, task, _))
    "accept" -> {
      use claim_no <- seen
      tasks.accept(board.store, board_id:, task_id:, claim_no:)
      |> shared.refusable
    }
    "send_back" -> {
      use claim_no <- seen
      use <- bool.guard(
        evidence.required(task.body)
          && string.trim(option.unwrap(wanted.note, "")) == "",
        Error(shared.Refused(tasks.Invalid("note"))),
      )
      tasks.send_back(
        board.store,
        board_id:,
        task_id:,
        claim_no:,
        note: wanted.note,
      )
      |> shared.refusable
    }
    "unblock" -> {
      use claim_no <- seen
      tasks.unblock(board.store, board_id:, task_id:, claim_no:)
      |> shared.refusable
    }
    "stop" ->
      seen(fn(revision) {
        use repeat <- result.try(stop(board, person_id, task, revision))
        planning.unschedule(board, task_id) |> result.replace(repeat)
      })
    "cancel" -> {
      use repeat <- result.try(cancel(board, task))
      planning.unschedule(board, task_id) |> result.replace(repeat)
    }
    "link" -> {
      use _ <- result.try(list.try_each(wanted.waits_for, exists(board, _)))
      links(board, task_id, wanted.waits_for, tasks.link)
    }
    "unlink" -> links(board, task_id, wanted.waits_for, tasks.unlink)
    _ -> Error(shared.Refused(tasks.Invalid("action")))
  }
}

/// Nobody, the agent or a current member of the team.
pub fn check_assignee(
  board: Board,
  assignee: Option(String),
) -> Result(Nil, Problem) {
  case assignee {
    None -> Ok(Nil)
    Some(name) if name == shared.agent -> Ok(Nil)
    Some(person) ->
      case board.context.conversations.may_use(person, shared.id(board)) {
        Ok(Nil) -> Ok(Nil)
        Error(refusal) -> Error(shared.Members(refusal))
      }
      |> result.map_error(not_a_member)
  }
}

fn not_a_member(problem: Problem) -> Problem {
  case problem {
    shared.Members(refusal) ->
      case refusal {
        rights.NotFound | rights.Denied | rights.Invalid(..) ->
          shared.Refused(tasks.Invalid("assignee"))
        rights.TryAgain
        | rights.TeamExists
        | rights.RoleChanged
        | rights.LastAdministrator
        | rights.AdministratorExists
        | rights.Failed(..) -> problem
      }
    shared.Refused(..)
    | shared.Turn(..)
    | shared.NotAssignee
    | shared.NoSandbox
    | shared.ConversationUsed -> problem
  }
}

fn assign(
  board: Board,
  task: tasks.Task,
  assignee: Option(String),
  assignment: Option(Int),
) -> Result(tasks.Outcome, Problem) {
  use seen <- result.try(option.to_result(
    assignment,
    shared.Refused(tasks.Invalid("assignment")),
  ))
  let acceptance = shared.acceptance(board, assignee)
  use _ <- result.try(
    evidence.check_review(task.body, acceptance) |> shared.refusable,
  )
  use _ <- result.try(check_assignee(board, assignee))
  task_assignments.assign(
    board.store,
    board_id: shared.id(board),
    task_id: task.task_id,
    seen:,
    assignee:,
    acceptance:,
  )
  |> shared.refusable
}

/// Looked at before the first link, so that an unknown task leaves none.
fn exists(board: Board, parent_id: String) -> Result(Nil, Problem) {
  case shared.get(board, parent_id) {
    Ok(_) -> Ok(Nil)
    Error(problem) ->
      case problem == shared.Refused(tasks.Invalid("task_id")) {
        True -> Error(shared.Refused(tasks.Invalid("parent_id")))
        False -> Error(problem)
      }
  }
}

fn links(
  board: Board,
  task_id: String,
  parents: List(String),
  change: fn(tasks.Store, String, String, String) ->
    Result(tasks.Outcome, tasks.Refusal),
) -> Result(tasks.Outcome, Problem) {
  use <- bool.guard(
    parents == [],
    Error(shared.Refused(tasks.Invalid("waits_for"))),
  )
  list.try_fold(parents, tasks.Repeated, fn(previous, parent_id) {
    use outcome <- result.map(
      change(board.store, shared.id(board), parent_id, task_id)
      |> shared.refusable,
    )
    case outcome {
      tasks.Applied -> tasks.Applied
      tasks.Repeated -> previous
    }
  })
}

fn attempt_of(
  board: Board,
  task_id: String,
  claim_no: Int,
) -> Result(Option(task_assignments.Attempted), Problem) {
  use attempts <- result.map(shared.attempts(board, task_id))
  list.find(attempts, fn(attempt) { attempt.claim_no == claim_no })
  |> option.from_result
}

/// Only for a task of a person: the agent closes nothing, its turn does.
fn finish(
  board: Board,
  person_id: String,
  task: tasks.Task,
  revision: Int,
  text: Option(String),
) -> Result(tasks.Outcome, Problem) {
  use <- bool.guard(
    task.assignee != Some(person_id) || evidence.required(task.body),
    Error(shared.NotAssignee),
  )
  let end = fn(claim_no) {
    tasks.finish(
      board.store,
      board_id: shared.id(board),
      task_id: task.task_id,
      claim_no:,
      result: text,
    )
  }
  use found <- result.try(attempt_of(board, task.task_id, revision))
  use later <- result.try(attempt_of(board, task.task_id, revision + 1))
  case found, later {
    // The lease had expired and the first call claimed the task again.
    _, Some(later)
      if task.status == tasks.Done
      && later.result == text
      && task.claim_no == revision + 1
    -> Ok(tasks.Repeated)
    Some(attempt), _ -> settle.end_attempt(board, task, attempt, end)
    None, _ -> Error(shared.Refused(tasks.StaleClaim))
  }
}

/// A turn that works is not abandoned: `stop` ends it first. One that a start
/// opened since that look is stopped after the release: a start that comes later
/// sees the release and stops its turn itself.
fn release(
  board: Board,
  task: tasks.Task,
  revision: Int,
) -> Result(tasks.Outcome, Problem) {
  use attempts <- result.try(shared.attempts(board, task.task_id))
  use active <- result.try(shared.has_active_turn(board, task.task_id, attempts))
  use <- bool.guard(
    active && task.claim_no == revision,
    Error(shared.Refused(tasks.NotAllowed)),
  )
  let end = fn(claim_no) {
    tasks.release(
      board.store,
      board_id: shared.id(board),
      task_id: task.task_id,
      claim_no:,
    )
  }
  case list.find(attempts, fn(attempt) { attempt.claim_no == revision }) {
    Ok(attempt) -> {
      use outcome <- result.try(settle.end_attempt(board, task, attempt, end))
      use _ <- result.map(case shared.worker(attempt) {
        shared.Agent(person:, origin:) ->
          shared.stop(board, person, origin, task.task_id)
        shared.Person(..) -> Ok(Nil)
      })
      outcome
    }
    Error(Nil) -> Error(shared.Refused(tasks.StaleClaim))
  }
}

/// Stops the turn of the running attempt of the agent and settles the task. An
/// attempt without a turn is released.
fn stop(
  board: Board,
  person_id: String,
  task: tasks.Task,
  revision: Int,
) -> Result(tasks.Outcome, Problem) {
  use <- bool.guard(
    task.claim_no != revision,
    Error(shared.Refused(tasks.StaleClaim)),
  )
  case task.status {
    tasks.Todo | tasks.Ready -> Ok(tasks.Repeated)
    tasks.Running if task.assignee == Some(shared.agent) -> {
      use attempts <- result.try(shared.attempts(board, task.task_id))
      case shared.latest_run(attempts) {
        Some(#(person, origin)) -> {
          use found <- result.try(shared.turn(
            board,
            person,
            origin,
            task.task_id,
          ))
          // Between two cycles of a goal nothing works: the card is released.
          use goal <- result.try(shared.is_goal(board, task.task_id))
          let found =
            option.map(found, fn(found) {
              !goal || shared.is_active({ found.1 }.state)
            })
          case found {
            Some(True) -> {
              use _ <- result.map(shared.stop(
                board,
                person,
                origin,
                task.task_id,
              ))
              // The release that follows is the hub's, so the member who
              // asked for the stop is named here.
              record.keep(
                board.context,
                record.action(
                  audit.Person(person_id),
                  None,
                  "task.stop",
                  "task/" <> task.task_id,
                  audit.Done,
                ),
              )
              let _turn = settle.task(board.context, board.team, task)
              tasks.Applied
            }
            Some(False) | None -> release(board, task, revision)
          }
        }
        None -> Error(shared.Refused(tasks.NotAllowed))
      }
    }
    tasks.Running
    | tasks.Blocked
    | tasks.Review
    | tasks.Done
    | tasks.Cancelled -> Error(shared.Refused(tasks.NotAllowed))
  }
}

/// A cancelled parent is never done, so the tasks that wait for it are unlinked.
/// The task is cancelled before its turn is stopped: a start at the same time
/// then sees the cancel and stops the turn itself.
fn cancel(board: Board, task: tasks.Task) -> Result(tasks.Outcome, Problem) {
  let task_id = task.task_id
  let board_id = shared.id(board)
  use <- bool.guard(
    task.status == tasks.Done,
    Error(shared.Refused(tasks.NotAllowed)),
  )
  use waiting <- result.try(
    tasks.waiting_for(board.store, board_id:, task_id:) |> shared.refusable,
  )
  use _ <- result.try(
    list.try_each(waiting, fn(child_id) {
      tasks.unlink(board.store, board_id:, parent_id: task_id, child_id:)
      |> shared.refusable
    }),
  )
  use repeat <- result.try(
    tasks.cancel(board.store, board_id:, task_id:) |> shared.refusable,
  )
  use attempts <- result.try(shared.attempts(board, task_id))
  case shared.latest_run(attempts) {
    Some(#(person, origin)) ->
      shared.stop(board, person, origin, task_id) |> result.replace(repeat)
    None -> Ok(repeat)
  }
}
