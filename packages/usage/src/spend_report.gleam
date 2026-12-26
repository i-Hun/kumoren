//// Public entry for the report of spend that people read. `usage` is the entry
//// for money that moves.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import pog
import storage
import usage/read_report/postgres

/// What one row of a report stands for.
pub type Key {
  /// The day in UTC, as `2026-12-25`.
  ByDay
  /// The month in UTC, as `2026-12`.
  ByMonth
  ByModel
  ByTurn
  /// `person/<person id>`, empty for a request that no person pays.
  ByPerson
  /// `team/<name>`, empty for a request of no team. A request counts for each
  /// team of its person, so the sum may be more than was spent.
  ByTeam
}

/// `held_micro` is the maximums of the requests whose price is not known. It is
/// never added to the settled money. The tokens are those of the settled ones.
pub type Row {
  Row(
    key: String,
    requests: Int,
    settled_micro: Int,
    held_micro: Int,
    input_tokens: Int,
    output_tokens: Int,
  )
}

/// The sent requests of a period, by key. `of` keeps only what counts for one
/// account; `None` is everything. `since` is the first day in UTC that counts,
/// as `2026-12-01`; `None` is the whole history.
pub fn read(
  db: pog.Connection,
  period period: String,
  since since: Option(String),
  of account: Option(String),
  by key: Key,
) -> Result(List(Row), storage.Failure) {
  let #(column, share) = case key {
    ByDay -> #("day", "")
    ByMonth -> #("month", "")
    ByModel -> #("model", "")
    ByTurn -> #("turn", "")
    ByPerson -> #("share", "person/%")
    ByTeam -> #("share", "team/%")
  }
  let account = case account {
    Some(account) -> account
    None -> ""
  }
  let since = case since {
    Some(since) -> since
    None -> ""
  }
  use rows <- result.map(postgres.report(
    db,
    period,
    account,
    column,
    share,
    since,
  ))
  use row <- list.map(rows)
  Row(
    key: row.key,
    requests: row.requests,
    settled_micro: row.settled_micro,
    held_micro: row.unsettled_micro,
    input_tokens: row.input_tokens,
    output_tokens: row.output_tokens,
  )
}
