//// Public entry for the windows of a limit: all of a period, a day and a month,
//// both of UTC. `usage` sets a limit of each, with the window as its period.

import gleam/list
import gleam/option.{type Option}
import gleam/result
import pog
import storage
import usage/read_limits/postgres

/// The period of a limit that starts over at the start of each day.
pub const day = "day"

/// The period of a limit that starts over at the start of each month.
pub const month = "month"

/// What an account used in one window up to now. `window` is `day`, `month` or
/// the period that was asked for.
pub type Window {
  Window(
    account: String,
    window: String,
    limit_micro: Option(Int),
    used_micro: Int,
  )
}

/// The three windows of each of these accounts. It reads one total for each,
/// however long the history is.
pub fn read(
  db: pog.Connection,
  accounts: List(String),
  period: String,
) -> Result(List(Window), storage.Failure) {
  use rows <- result.map(postgres.windows(db, accounts, period))
  use row <- list.map(rows)
  Window(
    account: row.account,
    window: row.kind,
    limit_micro: row.limit_micro,
    used_micro: row.used_micro,
  )
}
