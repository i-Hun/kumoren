//// What the parts of the board of a team share: its ids, the refusals of a
//// call and the turns behind the attempts of the agent.

import audit
import gleam/bit_array
import gleam/crypto
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/autonomy
import hub/context.{type Context}
import rights
import sessions
import task_assignments
import task_goals
import tasks

/// The assignee of a task that the agent does.
pub const agent = "agent"

/// One day, the longest lease of a task.
pub const lease_seconds = 86_400

/// The board of one team, and the store that names who changes it.
pub type Board {
  Board(context: Context, team: String, store: tasks.Store)
}

pub type Problem {
  Refused(tasks.Refusal)
  Turn(sessions.Refusal)
  Members(rights.Refusal)
  NotAssignee
  NoSandbox
  /// The starter wrote into the conversation of an attempt before the board did.
  ConversationUsed
}

pub fn new(context: Context, team: String, actor: audit.Actor) -> Board {
  Board(context:, team:, store: context.board_store(actor))
}

/// Nobody accepts what a person did, and with full autonomy nobody accepts what the
/// agent did either. The task keeps what held when it got its assignee.
pub fn acceptance(
  board: Board,
  assignee: Option(String),
) -> task_assignments.Acceptance {
  case
    assignee == Some(agent) && autonomy.needs_acceptance(board.context.autonomy)
  {
    True -> task_assignments.needs_review
    False -> task_assignments.no_review
  }
}

pub fn id(board: Board) -> String {
  "team/" <> board.team
}

pub fn refusable(result: Result(a, tasks.Refusal)) -> Result(a, Problem) {
  result.map_error(result, Refused)
}

pub fn get(board: Board, task_id: String) -> Result(tasks.Task, Problem) {
  tasks.get(board.store, board_id: id(board), task_id:) |> refusable
}

pub fn attempts(
  board: Board,
  task_id: String,
) -> Result(List(task_assignments.Attempted), Problem) {
  task_assignments.attempts(board.store, board_id: id(board), task_id:)
  |> refusable
}

pub fn digest(parts: List(String)) -> String {
  let text = string.join(parts, "\n")
  crypto.hash(crypto.Sha256, <<text:utf8>>)
  |> bit_array.base16_encode
  |> string.lowercase
}

/// Who holds an attempt.
pub type Worker {
  /// `origin` is the attempt whose conversation holds the work: a later claim
  /// of an expired attempt keeps it.
  Agent(person: String, origin: Int)
  Person(id: String)
}

pub fn worker(attempt: task_assignments.Attempted) -> Worker {
  let at = fn(person) { Agent(person:, origin: attempt.claim_no) }
  case string.split(attempt.worker_id, "/") {
    ["agent", person] -> at(person)
    ["agent", person, origin] ->
      int.parse(origin)
      |> result.map(Agent(person, _))
      |> result.lazy_unwrap(fn() { at(person) })
    ["person", person] -> Person(person)
    _ -> Person(attempt.worker_id)
  }
}

/// The last attempt that the agent made.
pub fn latest_run(
  attempts: List(task_assignments.Attempted),
) -> Option(#(String, Int)) {
  list.fold(attempts, None, fn(found, attempt) {
    case worker(attempt) {
      Agent(person:, origin:) -> Some(#(person, origin))
      Person(..) -> found
    }
  })
}

/// The name of the conversation of one attempt, at most 64 characters.
pub fn conversation_name(revision: Int, task_id: String) -> String {
  "task-"
  <> int.to_string(revision)
  <> "-"
  <> string.slice(digest([task_id]), at_index: 0, length: 32)
}

/// The board must have written the first message, even if the starter moved
/// another message ahead of it in the queue.
pub fn opening(entries: List(sessions.Entry)) -> Option(sessions.Entry) {
  list.find(entries, fn(entry) { entry.sequence == 1 }) |> option.from_result
}

/// The turn of an attempt and its session: the one the board's opening
/// message started, or the one of the message of its
/// current cycle, for a goal. The starter may write more there, and that is not
/// the work of the task. It asks no membership: a run is settled and
/// stopped also after its starter left the team.
pub fn turn(
  board: Board,
  person: String,
  origin: Int,
  task_id: String,
) -> Result(Option(#(String, sessions.Turn)), Problem) {
  let name = conversation_name(origin, task_id)
  case board.context.conversations.find_team(person, board.team, name) {
    Error(refusal) ->
      case refusal == rights.NotFound {
        True -> Ok(None)
        False -> Error(Members(refusal))
      }
    Ok(session_id) -> {
      use cycles <- result.try(
        task_goals.cycles(goals(board.context), task_id) |> refusable,
      )
      use entries <- result.map(entries(board.context, session_id))
      let current =
        list.filter(cycles, fn(cycle) { cycle.key.claim_no == origin })
        |> list.last
      case current {
        Ok(cycle) if cycle.key.cycle_no > 1 -> cycle_turn(entries, cycle)
        Ok(_) | Error(Nil) ->
          opening(entries) |> option.then(fn(first) { first.turn })
      }
      |> option.map(fn(turn) { #(session_id, turn) })
    }
  }
}

pub fn goals(context: Context) -> task_goals.Store {
  task_goals.postgres(context.db)
}

/// The turn of the message of a cycle, none while it is not sent or waits.
pub fn cycle_turn(
  entries: List(sessions.Entry),
  cycle: task_goals.Cycle,
) -> Option(sessions.Turn) {
  list.find(entries, fn(entry) {
    Some(entry.sequence) == cycle.message_sequence
  })
  |> option.from_result
  |> option.then(fn(entry) { entry.turn })
}

/// Whether the card has a criterion that the hub checks.
pub fn is_goal(board: Board, task_id: String) -> Result(Bool, Problem) {
  task_goals.plan(goals(board.context), task_id)
  |> result.map(fn(plan) { option.is_some(plan.goal) })
  |> refusable
}

/// The messages of a conversation, none when nobody has written yet.
pub fn entries(
  context: Context,
  session_id: String,
) -> Result(List(sessions.Entry), Problem) {
  case sessions.read_session(context.turns, session_id:) {
    Ok(entries) -> Ok(entries)
    Error(refusal) ->
      case refusal == sessions.UnknownSession {
        True -> Ok([])
        False -> Error(Turn(refusal))
      }
  }
}

pub fn is_active(state: sessions.State) -> Bool {
  case state {
    sessions.Running | sessions.Waiting | sessions.Stopping -> True
    sessions.Stopped | sessions.Done(..) | sessions.Failed(..) -> False
  }
}

/// Whether the latest attempt of the agent still has a turn that works.
pub fn has_active_turn(
  board: Board,
  task_id: String,
  attempts: List(task_assignments.Attempted),
) -> Result(Bool, Problem) {
  case latest_run(attempts) {
    None -> Ok(False)
    Some(#(person, origin)) -> {
      use found <- result.map(turn(board, person, origin, task_id))
      case found {
        Some(#(_, turn)) -> is_active(turn.state)
        None -> False
      }
    }
  }
}

/// Asks the turn of the attempt to stop. What the starter wrote later is a
/// conversation of their own and goes on.
pub fn stop(
  board: Board,
  person: String,
  origin: Int,
  task_id: String,
) -> Result(Nil, Problem) {
  use found <- result.try(turn(board, person, origin, task_id))
  case found {
    None -> Ok(Nil)
    Some(#(session_id, turn)) -> stop_turn(board.context, session_id, turn)
  }
}

/// A turn that has ended stays as it is.
pub fn stop_turn(
  context: Context,
  session_id: String,
  turn: sessions.Turn,
) -> Result(Nil, Problem) {
  case turn.state {
    sessions.Running | sessions.Waiting ->
      case
        sessions.stop_turn(context.turns, session_id:, turn_id: turn.turn_id)
      {
        Ok(_) -> Ok(Nil)
        Error(refusal) ->
          case refusal == sessions.TurnFinished {
            True -> Ok(Nil)
            False -> Error(Turn(refusal))
          }
      }
    sessions.Stopping
    | sessions.Stopped
    | sessions.Done(..)
    | sessions.Failed(..) -> Ok(Nil)
  }
}
