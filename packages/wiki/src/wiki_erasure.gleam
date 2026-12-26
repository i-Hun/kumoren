//// What a deletion takes from the wiki (ADR-0103). Both run in the transaction
//// of the caller.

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
  use gone <- result.try(run(sql.erase_sources(tx, sources)))
  let pages = list.map(gone.rows, fn(row) { row.page_id })
  use _ <- result.map(run(sql.drop_empty(tx, pages)))
  Nil
}

fn run(done: Result(a, pog.QueryError)) -> Result(a, storage.Failure) {
  result.map_error(done, storage.failure)
}
