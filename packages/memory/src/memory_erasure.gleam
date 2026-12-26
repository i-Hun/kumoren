//// The second public file of the memory module, because `memory` is full: the
//// erasure of many records at once (ADR-0103). Each one leaves the search
//// index as a deleted record does.

import gleam/list
import gleam/result
import memory/erase/sql
import memory/sql as records
import pog
import storage

/// Which records go.
pub type Which {
  /// What the agent wrote down in these turns, and the copies of it in teams.
  OfTurns(turn_ids: List(String))
  /// Every record of this person, those in teams too.
  OfAuthor(person: String)
  /// What nobody has changed for this many days, at most `limit` at once.
  Unchanged(days: Int, limit: Int)
}

/// A correction or erasure must not race the publication of an older revision.
pub fn current(
  tx: pog.Connection,
  person: String,
  id: String,
  revision: String,
) -> Result(Bool, storage.Failure) {
  use found <- result.map(
    sql.current_revision(tx, person, id, revision)
    |> result.map_error(storage.failure),
  )
  found.count == 1
}

/// A repeated correction must not retract evidence of the unchanged record.
pub fn changes(
  tx: pog.Connection,
  person: String,
  id: String,
  text: String,
) -> Result(Bool, storage.Failure) {
  use found <- result.map(
    records.lock_own(tx, id, person) |> result.map_error(storage.failure),
  )
  case found.rows {
    [row, ..] -> row.text != text
    [] -> False
  }
}

/// Returns the ids so that dependent evidence goes in the same transaction.
pub fn erase(
  tx: pog.Connection,
  which: Which,
) -> Result(List(String), storage.Failure) {
  use ids <- result.try(chosen(tx, which) |> result.map_error(storage.failure))
  use erased <- result.try(
    sql.erase_records(tx, ids) |> result.map_error(storage.failure),
  )
  use _ <- result.map(
    list.try_each(erased.rows, fn(row) {
      records.mark_changed(tx, row.record_id)
      |> result.map_error(storage.failure)
    }),
  )
  list.map(erased.rows, fn(row) { row.record_id })
}

fn chosen(
  tx: pog.Connection,
  which: Which,
) -> Result(List(String), pog.QueryError) {
  case which {
    OfTurns(turn_ids) ->
      sql.records_of_turns(tx, turn_ids)
      |> result.map(fn(found) {
        list.map(found.rows, fn(row) { row.record_id })
      })
    OfAuthor(person) ->
      sql.records_of_author(tx, person)
      |> result.map(fn(found) {
        list.map(found.rows, fn(row) { row.record_id })
      })
    Unchanged(days, limit) ->
      sql.old_records(tx, days, limit)
      |> result.map(fn(found) {
        list.map(found.rows, fn(row) { row.record_id })
      })
  }
}
