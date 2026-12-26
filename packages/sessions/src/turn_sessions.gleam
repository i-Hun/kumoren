//// Public entry for the sessions and opening messages of turns.
//// `sessions` is the entry for one conversation.

import gleam/dict.{type Dict}
import gleam/result
import pog
import sessions/turn_sessions/postgres
import storage

/// The request key and text of the message that opened a claimed turn.
pub const message = postgres.message

/// The session id by turn id, one query for all. A turn that no session has is
/// not in it.
pub fn read(
  db: pog.Connection,
  turn_ids: List(String),
) -> Result(Dict(String, String), storage.Failure) {
  postgres.sessions_of(db, turn_ids) |> result.map(dict.from_list)
}
