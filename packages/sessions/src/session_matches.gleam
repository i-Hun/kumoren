//// Find past turns in the conversations that the caller has authorized.
//// Neither a private draft nor the history of tools is part of an excerpt.

import gleam/result
import pog
import sessions/search_turns/query as term
import sessions/search_turns/sql
import storage

pub type Query =
  term.Query

pub const query = term.new

pub type Match =
  sql.FindTurnsRow

/// At most twenty turns, newest first. A removed conversation stays out of
/// the results until it returns to the conversation list.
pub fn find(
  db: pog.Connection,
  ids: List(String),
  query: Query,
) -> Result(List(Match), storage.Failure) {
  case ids {
    [] -> Ok([])
    _ -> {
      use found <- result.map(
        sql.find_turns(db, ids, term.text(query))
        |> result.map_error(storage.failure),
      )
      found.rows
    }
  }
}
