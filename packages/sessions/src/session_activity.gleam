//// Public entry for what a list of conversations shows of many sessions at
//// once, and for what their person has seen. Whose the sessions are the caller
//// knows: this checks no right.

import gleam/list
import gleam/option.{type Option}
import gleam/result
import pog
import sessions/activity/postgres
import sessions/conversation_list/postgres as conversation_list
import storage

/// One conversation of `sessions.conversations`.
pub type Listed =
  conversation_list.Entry

/// What a turn is now. `Waiting` has a deadline ahead and no engine works on
/// it.
pub type Phase {
  Running
  Waiting
  Stopping
  Stopped
  Done
  Failed
}

pub type Turn {
  Turn(turn_id: String, phase: Phase)
}

pub type Activity {
  Activity(
    session_id: String,
    /// Every turn, oldest first.
    turn_ids: List(String),
    /// The running turn, or the one of the latest message if none runs.
    turn: Turn,
    /// The news that the person has seen last.
    seen_mark: Option(String),
  )
}

/// One query for all of them. A session without a turn is not in the answer.
pub fn read(
  db: pog.Connection,
  session_ids: List(String),
) -> Result(List(Activity), storage.Failure) {
  use found <- result.map(postgres.read(db, session_ids))
  list.map(found, fn(session) {
    Activity(
      session_id: session.session_id,
      turn_ids: session.turn_ids,
      turn: Turn(session.turn_id, phase(session.phase)),
      seen_mark: session.seen_mark,
    )
  })
}

/// No automated opening or correction, read or not. An unread correction can
/// move to a later turn when the first one stops.
pub const interactive = postgres.interactive

/// May be repeated.
pub fn mark_seen(
  db: pog.Connection,
  session_id: String,
  mark: String,
) -> Result(Nil, storage.Failure) {
  postgres.mark_seen(db, session_id, mark)
}

fn phase(phase: postgres.Phase) -> Phase {
  case phase {
    postgres.Running -> Running
    postgres.Waiting -> Waiting
    postgres.Stopping -> Stopping
    postgres.Stopped -> Stopped
    postgres.Done -> Done
    postgres.Failed -> Failed
  }
}
