//// This module contains the code to run the sql queries defined in
//// `./test/wiki/db/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `waiting` query
/// defined in `./test/wiki/db/sql/waiting.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type WaitingRow {
  WaitingRow(pid: Int)
}

/// Wait for both first writers to reach the primary key held by this transaction.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn waiting(
  db: pog.Connection,
) -> Result(pog.Returned(WaitingRow), pog.QueryError) {
  let decoder = {
    use pid <- decode.field(0, decode.int)
    decode.success(WaitingRow(pid:))
  }

  "-- Wait for both first writers to reach the primary key held by this transaction.
select pid from pg_stat_get_activity(null)
where pg_backend_pid() = any(pg_blocking_pids(pid));
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}
