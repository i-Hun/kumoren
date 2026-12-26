//// Whether something from outside has reached a session. What the agent wants
//// to keep for later then waits for a yes of its person (ADR-0020).

import gleam/bool
import gleam/list
import gleam/option
import gleam/result
import gleam/string
import history
import hub/context.{type Context}
import hub/memory_consent
import sessions

/// The history that says whether a session is clean was not read.
pub type Unread {
  SessionUnread(sessions.Refusal)
  TurnUnread(history.Refusal)
}

pub fn detail(unread: Unread) -> String {
  case unread {
    SessionUnread(refusal) -> string.inspect(refusal)
    TurnUnread(refusal) -> string.inspect(refusal)
  }
}

/// Every turn of the session so far. A history that cannot be read is never
/// clean.
pub fn reached(context: Context, session_id: String) -> Result(Bool, Unread) {
  use entries <- result.try(
    sessions.read_session(context.turns, session_id:)
    |> result.map_error(SessionUnread),
  )
  use <- bool.guard(
    list.any(entries, fn(entry) {
      entry.correction != option.Some(sessions.Cancelled)
      && memory_consent.brings_outside(entry.text)
    }),
    Ok(True),
  )
  list.filter_map(entries, fn(entry) {
    option.to_result(entry.turn, Nil) |> result.map(fn(turn) { turn.turn_id })
  })
  |> of_turns(context, _)
}

fn of_turns(context: Context, turns: List(String)) -> Result(Bool, Unread) {
  case turns {
    [] -> Ok(False)
    [turn_id, ..rest] -> {
      use events <- result.try(
        history.read_history(context.history, turn_id:)
        |> result.map_error(TurnUnread),
      )
      case memory_consent.outside(list.map(events, fn(one) { one.event })) {
        True -> Ok(True)
        False -> of_turns(context, rest)
      }
    }
  }
}
