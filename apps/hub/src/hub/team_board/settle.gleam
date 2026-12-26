//// Moves a running task of the agent to where its turn is. The agent has no
//// way to do it itself. Every step is safe to repeat and to run in several
//// hubs; a periodic actor does it for tasks that nobody looks at.

import audit
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import gleam/string
import hub/answer
import hub/context.{type Context}
import hub/guard
import hub/split_parts
import hub/task_evidence as evidence
import hub/team_board/cycles
import hub/team_board/shared.{type Board, type Problem, Agent, Person}
import sessions
import task_assignments
import task_goals
import tasks
import wisp

const every_ms = 2000

/// The characters that a result of a task may have.
const result_limit = 100_000

/// Settles the task, if the agent runs it. The task must be one of this board.
/// The answer is the turn that it read for a running task of the agent.
pub fn task(
  context: Context,
  team: String,
  task: tasks.Task,
) -> Option(sessions.Turn) {
  let board = shared.new(context, team, audit.Engine)
  case task.status == tasks.Running && task.assignee == Some(shared.agent) {
    True ->
      case running(board, task) {
        Ok(turn) -> turn
        Error(problem) -> {
          report(task.task_id, Error(problem))
          None
        }
      }
    False -> None
  }
}

fn running(
  board: Board,
  task: tasks.Task,
) -> Result(Option(sessions.Turn), Problem) {
  use attempts <- result.try(shared.attempts(board, task.task_id))
  let latest =
    list.last(attempts)
    |> result.map(fn(attempt) { #(attempt, shared.worker(attempt)) })
  case latest {
    Ok(#(attempt, Agent(person:, origin:))) -> {
      use found <- result.try(shared.turn(board, person, origin, task.task_id))
      case found {
        None -> Ok(None)
        Some(#(_, turn)) -> {
          let moved = follow(board, task, attempt, origin, turn.state)
          report(task.task_id, moved)
          Ok(Some(turn))
        }
      }
    }
    Ok(#(_, Person(..))) | Error(Nil) -> Ok(None)
  }
}

fn follow(
  board: Board,
  task: tasks.Task,
  attempt: task_assignments.Attempted,
  origin: Int,
  state: sessions.State,
) -> Result(Nil, Problem) {
  let board_id = shared.id(board)
  let task_id = task.task_id
  let end = fn(change) {
    end_attempt(board, task, attempt, change)
    |> result.replace(Nil)
  }
  case state {
    sessions.Done(answer:, ..) -> {
      // The result of a goal is checked first, by `team_board/goal_loop`.
      use goal <- result.try(shared.is_goal(board, task_id))
      case goal {
        True -> keep_lease(board, task_id, attempt.claim_no)
        False -> finish(board, task, attempt, answer)
      }
    }
    sessions.Failed(code:) -> {
      use claim_no <- end
      tasks.block(
        board.store,
        board_id:,
        task_id:,
        claim_no:,
        reason: tasks.Transient,
        note: code,
      )
    }
    sessions.Stopped -> {
      // A goal past its limits was stopped for them: the hub that did it may
      // not have lived to block the card.
      use reason <- result.try(limit_reached(board, task_id, origin))
      use claim_no <- end
      case reason {
        None -> tasks.release(board.store, board_id:, task_id:, claim_no:)
        Some(note) ->
          tasks.block(
            board.store,
            board_id:,
            task_id:,
            claim_no:,
            reason: tasks.NeedsInput,
            note:,
          )
      }
    }
    sessions.Running | sessions.Waiting | sessions.Stopping ->
      keep_lease(board, task_id, attempt.claim_no)
  }
}

/// Both a classic turn and a passed goal submit exactly the text the reviewer
/// will see. Check after clipping: evidence outside the stored result is lost.
pub fn finish(
  board: Board,
  task: tasks.Task,
  attempt: task_assignments.Attempted,
  stored: String,
) -> Result(Nil, Problem) {
  let required = evidence.required(task.body)
  let text = case required {
    True -> answer.personal(stored) |> result.unwrap(stored)
    False -> stored
  }
  let text = clip(text, result_limit)
  let board_id = shared.id(board)
  let task_id = task.task_id
  let missing =
    required
    && {
      task.acceptance != task_assignments.needs_review
      || string.contains(text, "\u{0000}")
      || !evidence.present(text)
    }
  end_attempt(board, task, attempt, fn(claim_no) {
    case missing {
      True ->
        tasks.block(
          board.store,
          board_id:,
          task_id:,
          claim_no:,
          reason: tasks.NeedsInput,
          note: "Unblock and start again. " <> evidence.instruction,
        )
      False ->
        tasks.finish(
          board.store,
          board_id:,
          task_id:,
          claim_no:,
          result: Some(text),
        )
    }
  })
  |> result.replace(Nil)
}

fn keep_lease(
  board: Board,
  task_id: String,
  claim_no: Int,
) -> Result(Nil, Problem) {
  case
    tasks.heartbeat(
      board.store,
      board_id: shared.id(board),
      task_id:,
      claim_no:,
      ttl_seconds: shared.lease_seconds,
    )
  {
    Ok(_) -> Ok(Nil)
    // An expired lease is claimed again when the turn has ended.
    Error(refusal) ->
      case refusal == tasks.StaleClaim {
        True -> Ok(Nil)
        False -> Error(shared.Refused(refusal))
      }
  }
}

/// Why the goal of this attempt may not go on, none for a classic card.
fn limit_reached(
  board: Board,
  task_id: String,
  origin: Int,
) -> Result(Option(String), Problem) {
  let goals = shared.goals(board.context)
  use plan <- result.try(task_goals.plan(goals, task_id) |> shared.refusable)
  case plan.goal {
    None -> Ok(None)
    Some(goal) -> {
      use found <- result.try(
        task_goals.cycles(goals, task_id) |> shared.refusable,
      )
      list.filter(found, fn(cycle) { cycle.key.claim_no == origin })
      |> cycles.limit_reached(board.context, goal, _)
    }
  }
}

/// PostgreSQL counts code points.
pub fn clip(text: String, limit: Int) -> String {
  text
  |> string.to_utf_codepoints
  |> list.take(limit)
  |> string.from_utf_codepoints
}

/// Ends the attempt. When its lease ran out, the same worker claims the task
/// again and ends that claim: the work was done, so it is not lost.
pub fn end_attempt(
  board: Board,
  task: tasks.Task,
  attempt: task_assignments.Attempted,
  change: fn(Int) -> Result(tasks.Outcome, tasks.Refusal),
) -> Result(tasks.Outcome, Problem) {
  let first = change(attempt.claim_no)
  case first == Error(tasks.StaleClaim) {
    False -> shared.refusable(first)
    True -> {
      use now <- result.try(shared.get(board, task.task_id))
      case now.status == tasks.Running && now.claim_no == attempt.claim_no {
        False -> Error(shared.Refused(tasks.StaleClaim))
        True -> {
          use lease <- result.try(
            tasks.claim(
              board.store,
              board_id: shared.id(board),
              task_id: task.task_id,
              worker_id: successor(attempt),
              claim_key: "again-"
                <> shared.digest([task.task_id, int.to_string(now.claim_no)]),
              ttl_seconds: shared.lease_seconds,
              assignee: now.assignee,
            )
            |> shared.refusable,
          )
          change(lease.claim_no) |> shared.refusable
        }
      }
    }
  }
}

fn successor(attempt: task_assignments.Attempted) -> String {
  case shared.worker(attempt) {
    Agent(person:, origin:) ->
      "agent/" <> person <> "/" <> int.to_string(origin)
    Person(..) -> attempt.worker_id
  }
}

fn report(task_id: String, outcome: Result(Nil, Problem)) -> Nil {
  case outcome {
    Ok(Nil) -> Nil
    Error(problem) -> {
      // Somebody else moved the task between the read and the write.
      let moved = [
        shared.Refused(tasks.StaleClaim),
        shared.Refused(tasks.NotAllowed),
      ]
      case list.contains(moved, problem) {
        True -> Nil
        False ->
          wisp.log_warning(
            "task not settled: " <> task_id <> ": " <> string.inspect(problem),
          )
      }
    }
  }
}

pub fn supervised(context: Context) -> supervision.ChildSpecification(Nil) {
  supervision.worker(fn() { start(context, period_ms: every_ms) })
}

pub fn start(
  context: Context,
  period_ms period_ms: Int,
) -> actor.StartResult(Nil) {
  actor.new_with_initialiser(1000, fn(tick: Subject(Nil)) {
    process.send_after(tick, period_ms, Nil)
    actor.initialised(tick) |> Ok
  })
  |> actor.on_message(fn(tick, _) {
    guard.run("tasks not settled", fn() { pass(context) })
    guard.run("splits not settled", fn() { split_parts.pass(context) })
    process.send_after(tick, period_ms, Nil)
    actor.continue(tick)
  })
  |> actor.start
}

/// Settles the oldest running tasks of the agent on all boards.
pub fn pass(context: Context) -> Nil {
  let store = context.board_store(audit.Engine)
  case task_assignments.running(store, assignee: shared.agent) {
    Ok(found) -> {
      use #(board_id, task_id) <- list.each(found)
      case board_id {
        "team/" <> team ->
          case tasks.get(store, board_id:, task_id:) {
            Ok(found) -> {
              let _turn = task(context, team, found)
              Nil
            }
            Error(refusal) -> report(task_id, Error(shared.Refused(refusal)))
          }
        _ -> Nil
      }
    }
    Error(refusal) ->
      wisp.log_warning("tasks not settled: " <> string.inspect(refusal))
  }
}
