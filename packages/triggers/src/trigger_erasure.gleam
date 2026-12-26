//// The erasure of what people set to start (ADR-0103).

import gleam/result
import pog
import storage
import triggers/erase/sql

/// Deletes the triggers and wakes of this person with their history.
pub fn of_person(
  tx: pog.Connection,
  person_id: String,
) -> Result(Nil, storage.Failure) {
  sql.erase_of_person(tx, person_id)
  |> result.replace(Nil)
  |> result.map_error(storage.failure)
}

/// Deletes these conversations' wakes and the texts and events of their runs.
pub fn of_sessions(
  tx: pog.Connection,
  session_ids: List(String),
) -> Result(Nil, storage.Failure) {
  sql.erase_run_texts(tx, session_ids)
  |> result.replace(Nil)
  |> result.map_error(storage.failure)
}
