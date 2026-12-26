//// What a deletion takes from the wiki (ADR-0103). All run in the transaction
//// of the caller.

import gleam/bool
import gleam/list
import gleam/result
import pog
import storage
import wiki/erasure/sql

/// Every page and the switch of a person, and their name as an author of team
/// pages with the statements that are their own words.
pub fn person(
  tx: pog.Connection,
  person_id: String,
) -> Result(Nil, storage.Failure) {
  use _ <- result.try(run(sql.erase_scope(tx, "personal/" <> person_id)))
  use Nil <- result.try(sources(tx, ["person:" <> person_id]))
  use _ <- result.map(run(sql.forget_author(tx, person_id)))
  Nil
}

/// Every statement of these sources, in every version.
pub fn sources(
  tx: pog.Connection,
  sources: List(String),
) -> Result(Nil, storage.Failure) {
  erase(tx, "", sources, "")
}

/// Conversation names are local to the owner. A person's corrections survive
/// without the vanished citation, unlike statements copied from the source.
pub fn personal_sources(
  tx: pog.Connection,
  scope: String,
  sources: List(String),
) -> Result(Nil, storage.Failure) {
  case scope {
    "personal/" <> person_id if person_id != "" ->
      erase(tx, scope, sources, "person:" <> person_id)
    _ -> Error(storage.Defect("not a personal wiki scope"))
  }
}

fn erase(
  tx: pog.Connection,
  scope: String,
  sources: List(String),
  corrected_by: String,
) -> Result(Nil, storage.Failure) {
  use <- bool.guard(sources == [], Ok(Nil))
  use locked <- result.try(run(sql.lock_sources(tx, scope, sources)))
  use <- bool.guard(locked.rows == [], Ok(Nil))
  let pages = list.map(locked.rows, fn(row) { row.id })
  use changed <- result.try(
    run(sql.erase_sources(tx, pages, sources, corrected_by)),
  )
  use _ <- result.try(run(sql.drop_empty(tx, pages)))
  use <- bool.guard(changed.rows == [], Ok(Nil))
  let heads = list.map(changed.rows, fn(row) { row.page_id })
  run(sql.advance_heads(tx, heads)) |> result.replace(Nil)
}

fn run(done: Result(a, pog.QueryError)) -> Result(a, storage.Failure) {
  result.map_error(done, storage.failure)
}
