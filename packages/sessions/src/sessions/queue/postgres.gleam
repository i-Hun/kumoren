import gleam/list
import gleam/result
import pog
import sessions/domain
import sessions/queue/sql
import sessions/sql as shared
import storage

pub type Message {
  Message(delivery: String, waiting: Bool, slot: Int)
}

/// The lock and the fresh snapshot stay with the caller until it commits.
pub fn selected(
  tx: pog.Connection,
  session: String,
  sequences: List(Int),
) -> Result(List(Message), storage.Failure) {
  use locked <- result.try(
    shared.lock_session(tx, session) |> result.map_error(storage.failure),
  )
  case locked.rows {
    [] -> Ok([])
    [_, ..] -> {
      use rows <- result.map(
        sql.selected(tx, session, sequences)
        |> result.map_error(storage.failure),
      )
      use row <- list.map(rows.rows)
      let waiting =
        domain.waiting(row.delivery, row.started, row.recorded, row.offered)
      Message(row.delivery, waiting, row.slot)
    }
  }
}

pub fn cancel(
  tx: pog.Connection,
  session: String,
  sequence: Int,
) -> Result(Nil, storage.Failure) {
  sql.cancel(tx, session, sequence)
  |> result.map_error(storage.failure)
  |> result.replace(Nil)
}

pub fn reorder(
  tx: pog.Connection,
  session: String,
  sequences: List(Int),
  slots: List(Int),
) -> Result(Nil, storage.Failure) {
  sql.reorder(tx, session, sequences, slots)
  |> result.map_error(storage.failure)
  |> result.replace(Nil)
}
