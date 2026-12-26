//// The start of a task. A task of the agent is a turn in the caller's own
//// conversation with the team; its budgets are those of any such turn. A
//// repeat finds the attempt and the message of the first call.

import gleam/bit_array
import gleam/bool
import gleam/crypto
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import hub/access
import hub/access_record
import hub/previous_result
import hub/task_evidence as evidence
import hub/team_board/shared.{type Board, type Problem}
import rights
import sessions
import task_assignments
import task_goals
import tasks

/// The characters that a message may have.
const message_limit = 32_000

/// Leaves room for the note and the result of an earlier attempt.
const body_limit = 21_000

/// `seen` is the attempt that the caller saw. The answer says whether this was
/// a repeat.
pub fn run(
  board: Board,
  person_id: String,
  task: tasks.Task,
  seen: Int,
) -> Result(tasks.Outcome, Problem) {
  let by_agent = task.assignee == Some(shared.agent)
  use _ <- result.try(
    evidence.check_review(task.body, task.acceptance) |> shared.refusable,
  )
  use <- bool.guard(
    !by_agent && task.assignee != Some(person_id),
    Error(shared.NotAssignee),
  )
  use <- bool.guard(
    by_agent && access.sandbox(board.context) == None,
    Error(shared.NoSandbox),
  )
  let worker_id = case by_agent {
    True -> shared.agent <> "/" <> person_id
    False -> "person/" <> person_id
  }
  use attempts <- result.try(shared.attempts(board, task.task_id))
  // The attempt that the first call of this one made.
  let mine =
    list.any(attempts, fn(attempt) {
      attempt.claim_no == seen + 1 && attempt.worker_id == worker_id
    })
  case mine && task.claim_no == seen + 1 {
    True ->
      case by_agent && task.status == tasks.Running {
        True ->
          open(board, person_id, task, seen + 1, attempts)
          |> result.replace(tasks.Repeated)
        False -> Ok(tasks.Repeated)
      }
    False -> {
      use <- bool.guard(
        task.claim_no != seen,
        Error(shared.Refused(tasks.StaleClaim)),
      )
      use active <- result.try(shared.has_active_turn(
        board,
        task.task_id,
        attempts,
      ))
      use <- bool.guard(active, Error(shared.Refused(tasks.NotAllowed)))
      // Creation can stop after saving the card but before saving its goal.
      // Leave the revision untouched so the same create can finish the plan.
      use _ <- result.try(case evidence.required(task.body) {
        False -> Ok(Nil)
        True -> {
          use has_goal <- result.try(shared.is_goal(board, task.task_id))
          evidence.check_criteria(task.body, has_goal) |> shared.refusable
        }
      })
      use lease <- result.try(claim(board, task, seen, worker_id))
      case by_agent {
        True ->
          open(board, person_id, task, lease.claim_no, attempts)
          |> result.replace(tasks.Applied)
        False -> Ok(tasks.Applied)
      }
    }
  }
}

fn claim(
  board: Board,
  task: tasks.Task,
  seen: Int,
  worker_id: String,
) -> Result(tasks.Lease, Problem) {
  tasks.claim(
    board.store,
    board_id: shared.id(board),
    task_id: task.task_id,
    worker_id:,
    claim_key: "start-" <> shared.digest([task.task_id, int.to_string(seen)]),
    ttl_seconds: shared.lease_seconds,
    assignee: task.assignee,
  )
  |> result.map_error(fn(refusal) {
    // Somebody else started this attempt first.
    case refusal == tasks.ClaimKeyReused {
      True -> shared.Refused(tasks.StaleClaim)
      False -> shared.Refused(refusal)
    }
  })
}

/// Sends the message of the attempt and stops it at once when the task was
/// cancelled or taken meanwhile, so no order of the two leaves a live turn.
fn open(
  board: Board,
  person_id: String,
  task: tasks.Task,
  revision: Int,
  attempts: List(task_assignments.Attempted),
) -> Result(Nil, Problem) {
  let name = shared.conversation_name(revision, task.task_id)
  use session_id <- result.try(
    conversation(board, person_id, name)
    |> result.map_error(shared.Members),
  )
  use plan <- result.try(
    task_goals.plan(shared.goals(board.context), task.task_id)
    |> shared.refusable,
  )
  let text = message(task, plan, revision, attempts)
  let cycle = task_goals.Key(task.task_id, claim_no: revision, cycle_no: 1)
  let refuse = fn() { abandon(board, person_id, task.task_id, revision) }
  // Looked at first, so that nothing is sent into a conversation that is used.
  use before <- result.try(shared.entries(board.context, session_id))
  let used = case before {
    [first, ..] -> first.text != text
    [] -> False
  }
  use <- bool.lazy_guard(used, refuse)
  // Before the message: the engine may claim its turn at once.
  use _ <- result.try(case plan.goal {
    Some(_) ->
      task_goals.open_cycle(shared.goals(board.context), cycle, session_id)
      |> shared.refusable
    None -> Ok(Nil)
  })
  use receipt <- result.try(
    board.context.accept_message(
      session_id,
      name,
      text,
      sessions.per_turn_sandbox,
    )
    |> result.map_error(shared.Turn),
  )
  use _ <- result.try(case plan.goal {
    Some(_) ->
      task_goals.sent(
        shared.goals(board.context),
        cycle,
        receipt.sequence,
        replaces: None,
      )
      |> shared.refusable
    None -> Ok(Nil)
  })
  use after <- result.try(shared.entries(board.context, session_id))
  let overtaken = case after {
    [first, ..] -> first.sequence != receipt.sequence
    [] -> False
  }
  use <- bool.lazy_guard(overtaken, fn() {
    let refused = refuse()
    use _ <- result.try(stop_message(board, session_id, receipt.sequence))
    refused
  })
  use now <- result.try(shared.get(board, task.task_id))
  let ours = now.claim_no == revision
  case ours && now.status != tasks.Cancelled && now.status != tasks.Ready {
    True -> Ok(Nil)
    False -> shared.stop(board, person_id, revision, task.task_id)
  }
}

/// Ends an attempt in whose conversation the starter wrote first: the answer to
/// that is no result of the task. The next start has another conversation.
fn abandon(
  board: Board,
  person_id: String,
  task_id: String,
  revision: Int,
) -> Result(Nil, Problem) {
  use _ <- result.try(
    tasks.release(
      board.store,
      board_id: shared.id(board),
      task_id:,
      claim_no: revision,
    )
    |> shared.refusable,
  )
  use _ <- result.try(shared.stop(board, person_id, revision, task_id))
  Error(shared.ConversationUsed)
}

/// Stops the turn that a message of this conversation opened, if it has one.
fn stop_message(
  board: Board,
  session_id: String,
  sequence: Int,
) -> Result(Nil, Problem) {
  use entries <- result.try(shared.entries(board.context, session_id))
  list.filter(entries, fn(entry) { entry.sequence == sequence })
  |> list.filter_map(fn(entry) { option.to_result(entry.turn, Nil) })
  |> list.try_each(shared.stop_turn(board.context, session_id, _))
}

/// The caller's conversation of this name with the agent, a new one if they
/// had none. The route has checked the membership.
pub fn conversation(
  board: Board,
  person_id: String,
  name: String,
) -> Result(String, rights.Refusal) {
  let context = board.context
  let new_id =
    crypto.strong_random_bytes(16)
    |> bit_array.base16_encode
    |> string.lowercase
  let found =
    context.conversations.open_team(person_id, board.team, name, new_id)
  case found, access_record.conversation(context, person_id, found) {
    Ok(_), Error(_) -> Error(rights.TryAgain)
    Ok(session_id), Ok(Nil) -> Ok(session_id)
    Error(refusal), _ -> Error(refusal)
  }
}

/// The same for every repeat of one attempt: it reads only what was before it.
fn message(
  task: tasks.Task,
  plan: task_goals.Plan,
  revision: Int,
  attempts: List(task_assignments.Attempted),
) -> String {
  let sent_back =
    list.fold(attempts, "", fn(found, attempt) {
      case
        attempt.claim_no < revision
        && attempt.answer == Some(task_assignments.SentBack)
      {
        True ->
          "\n\nYour result was sent back."
          <> section("Note", attempt.note)
          <> previous_result.section(attempt.result)
        False -> found
      }
    })
  let goal = case plan.goal {
    Some(goal) ->
      "\n\nThe result is checked against this criterion:\n" <> goal.criterion
    None -> ""
  }
  let opening = case evidence.criteria(task.body) {
    None -> task.title <> "\n\n" <> clip(task.body, body_limit)
    Some(criteria) ->
      clip(task.title, 1000)
      <> "\n\n"
      <> evidence.instruction
      <> "\n\n"
      <> clip(criteria, body_limit)
  }
  clip(opening <> goal <> sent_back, message_limit)
}

fn section(label: String, text: option.Option(String)) -> String {
  case text {
    Some(text) -> "\n\n" <> label <> ":\n" <> text
    None -> ""
  }
}

/// Code points are never fewer than the characters that a message counts.
fn clip(text: String, limit: Int) -> String {
  text
  |> string.to_utf_codepoints
  |> list.take(limit)
  |> string.from_utf_codepoints
}
