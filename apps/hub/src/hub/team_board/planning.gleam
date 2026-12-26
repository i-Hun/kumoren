//// The plan of a card and its deferred start, as a member changes them.

import gleam/bool
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/access
import hub/task_evidence as evidence
import hub/team_board/shared.{type Board, type Problem}
import task_goals
import tasks

pub fn unschedule(board: Board, task_id: String) -> Result(Nil, Problem) {
  task_goals.unschedule(shared.goals(board.context), task_id, note: "")
  |> shared.refusable
}

/// The attempt that the member saw, of a card of the agent.
fn of_the_agent(
  task: tasks.Task,
  revision: Int,
  field: String,
) -> Result(Nil, Problem) {
  use <- bool.guard(
    task.assignee != Some(shared.agent),
    Error(shared.Refused(tasks.Invalid(field))),
  )
  use <- bool.guard(
    task.claim_no != revision,
    Error(shared.Refused(tasks.StaleClaim)),
  )
  Ok(Nil)
}

pub fn plan(
  board: Board,
  task: tasks.Task,
  revision: Int,
  wanted: Option(Option(task_goals.Goal)),
) -> Result(tasks.Outcome, Problem) {
  use goal <- result.try(option.to_result(
    wanted,
    shared.Refused(tasks.Invalid("plan")),
  ))
  use _ <- result.try(of_the_agent(task, revision, "plan"))
  use _ <- result.try(
    evidence.check_criteria(task.body, goal != None) |> shared.refusable,
  )
  let goals = shared.goals(board.context)
  use now <- result.try(
    task_goals.plan(goals, task.task_id) |> shared.refusable,
  )
  use <- bool.guard(now.goal == goal, Ok(tasks.Repeated))
  task_goals.set_goal(goals, task.task_id, goal)
  |> result.replace(tasks.Applied)
  |> shared.refusable
}

/// The hub starts the card when it is due, as this member.
pub fn schedule(
  board: Board,
  person_id: String,
  task: tasks.Task,
  revision: Int,
  start_at: Option(Int),
) -> Result(tasks.Outcome, Problem) {
  use at <- result.try(option.to_result(
    start_at,
    shared.Refused(tasks.Invalid("start_at")),
  ))
  use _ <- result.try(of_the_agent(task, revision, "start_at"))
  use <- bool.guard(
    access.sandbox(board.context) == None,
    Error(shared.NoSandbox),
  )
  let goals = shared.goals(board.context)
  use now <- result.try(
    task_goals.plan(goals, task.task_id) |> shared.refusable,
  )
  let too_late = case now.goal {
    Some(task_goals.Goal(deadline: Some(deadline), ..)) -> deadline <= at
    Some(task_goals.Goal(deadline: None, ..)) | None -> False
  }
  use <- bool.guard(too_late, Error(shared.Refused(tasks.Invalid("start_at"))))
  let wanted = Some(task_goals.Start(at:, by: person_id))
  use <- bool.guard(now.start == wanted, Ok(tasks.Repeated))
  task_goals.schedule(goals, task.task_id, at:, by: person_id)
  |> result.replace(tasks.Applied)
  |> shared.refusable
}
