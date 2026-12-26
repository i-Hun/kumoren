//// Whether a turn is the part of a split (ADR-0080), and whether it may work
//// now. Only the first turn of the conversation of an executor is a part: what
//// the person writes there later is an ordinary turn.

import delegation
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context}
import models
import sessions
import storage
import usage
import wisp

/// Nobody knows now.
pub type Unread {
  Unread
}

/// The split that the conversation of an executor works for.
pub fn split_of(
  context: Context,
  session_id: String,
) -> Result(Option(delegation.Split), Unread) {
  delegation.of_part(context.db, session_id) |> result.map_error(unread)
}

pub fn unread(failure: storage.Failure) -> Unread {
  log(failure)
  Unread
}

pub fn log(failure: storage.Failure) -> Nil {
  case failure {
    storage.Unavailable -> Nil
    storage.Constraint(detail) | storage.Defect(detail) ->
      wisp.log_error("delegation: " <> detail)
  }
}

/// Only the opening message can start the executor. A cancellation does not
/// make the person's next message part of the split.
pub fn first_turn(
  context: Context,
  session_id: String,
) -> Result(Option(sessions.Turn), Unread) {
  use entries <- result.map(entries(context, session_id))
  list.first(entries)
  |> option.from_result
  |> option.then(fn(first) { first.turn })
}

fn entries(
  context: Context,
  session_id: String,
) -> Result(List(sessions.Entry), Unread) {
  case sessions.read_session(context.turns, session_id:) {
    Ok(entries) -> Ok(entries)
    Error(refusal) ->
      case refusal == sessions.UnknownSession {
        True -> Ok([])
        False -> {
          let what = string.inspect(refusal)
          wisp.log_warning("split: a session not read: " <> what)
          Error(Unread)
        }
      }
  }
}

/// The split of which this turn is a part.
pub fn part_of(
  context: Context,
  session_id: String,
  turn_id: String,
) -> Result(Option(delegation.Split), Unread) {
  use split <- result.try(split_of(context, session_id))
  case split {
    None -> Ok(None)
    Some(split) -> {
      use first <- result.map(first_turn(context, session_id))
      case first {
        Some(turn) if turn.turn_id == turn_id -> Some(split)
        Some(_) | None -> None
      }
    }
  }
}

/// The turn that split the work, with its state.
pub fn lead_turn(
  context: Context,
  split: delegation.Split,
) -> Result(Option(sessions.Turn), Unread) {
  use entries <- result.map(entries(context, split.lead_session_id))
  list.find_map(entries, fn(entry) {
    case entry.turn {
      Some(turn) if turn.turn_id == split.lead_turn_id -> Ok(turn)
      Some(_) | None -> Error(Nil)
    }
  })
  |> option.from_result
}

/// A part works only while the turn that split the work is live, the split is
/// open and its deadline has not passed.
pub fn may_work(
  context: Context,
  split: delegation.Split,
) -> Result(Bool, Unread) {
  case split.closed || split.expired {
    True -> Ok(False)
    False -> {
      use lead <- result.map(lead_turn(context, split))
      case lead {
        Some(turn) ->
          case turn.state {
            sessions.Running | sessions.Waiting -> True
            sessions.Stopping
            | sessions.Stopped
            | sessions.Done(..)
            | sessions.Failed(..) -> False
          }
        None -> False
      }
    }
  }
}

/// The turn whose limits a paid request counts against, and how much of them it
/// may use.
pub type Allowance {
  Allowance(turn_id: String, limit_micro: Int, request_limit: Int)
}

/// The requests of an executor count against the turn that split the work. They
/// leave that turn one request to take the answers in: its largest request so
/// far and a byte of input for every character of the longest answers.
pub fn allowance(
  context: Context,
  session_id: String,
  turn_id: String,
) -> Result(Allowance, Unread) {
  use split <- result.try(part_of(context, session_id, turn_id))
  case split {
    None ->
      Ok(Allowance(
        turn_id:,
        limit_micro: context.turn_limit_micro,
        request_limit: context.turn_request_limit,
      ))
    Some(split) -> {
      let lead = split.lead_turn_id
      use largest <- result.map(
        usage.largest_own_request(context.db, lead) |> result.map_error(unread),
      )
      let answers =
        string.repeat("x", list.length(split.parts) * delegation.answer_limit)
      let room =
        largest
        + models.maximum_micro(context.route, answers, 0)
        - models.smallest_request_micro(context.route)
      Allowance(
        turn_id: lead,
        limit_micro: int.max(0, context.turn_limit_micro - room),
        // A turn that split has made a request: a limit of one is used up.
        request_limit: int.max(1, context.turn_request_limit - 1),
      )
    }
  }
}
