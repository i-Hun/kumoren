//// The second public file of the webhooks module: what an erasure takes away
//// (ADR-0103). A notice holds ids and the name of a conversation.

import gleam/result
import pog
import storage
import webhooks
import webhooks/erase/sql

/// Deletes the notices about these turns.
pub fn turns(
  tx: pog.Connection,
  turn_ids: List(String),
) -> Result(Nil, storage.Failure) {
  sql.erase_turns(tx, turn_ids)
  |> result.replace(Nil)
  |> result.map_error(storage.failure)
}

/// Deletes the address of a person and every notice to it.
pub fn of_person(
  tx: pog.Connection,
  person_id: String,
) -> Result(Nil, storage.Failure) {
  let owner = webhooks.person_owner(person_id)
  use _ <- result.try(
    sql.erase_notices(tx, owner) |> result.map_error(storage.failure),
  )
  sql.erase_address(tx, owner)
  |> result.replace(Nil)
  |> result.map_error(storage.failure)
}
