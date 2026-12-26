//// This module contains the code to run the sql queries defined in
//// `./test/hub/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `count_open_transactions` query
/// defined in `./test/hub/sql/count_open_transactions.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type CountOpenTransactionsRow {
  CountOpenTransactionsRow(open: Int)
}

/// Connections to this database, other than the asking one, that hold a
/// transaction open while they wait. A single statement in flight does not count,
/// nor does another database of the server. This function is the source of the
/// view pg_stat_activity.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn count_open_transactions(
  db: pog.Connection,
) -> Result(pog.Returned(CountOpenTransactionsRow), pog.QueryError) {
  let decoder = {
    use open <- decode.field(0, decode.int)
    decode.success(CountOpenTransactionsRow(open:))
  }

  "-- Connections to this database, other than the asking one, that hold a
-- transaction open while they wait. A single statement in flight does not count,
-- nor does another database of the server. This function is the source of the
-- view pg_stat_activity.
select count(*) as open
from pg_stat_get_activity(pg_backend_pid()) as own
join pg_stat_get_activity(null) as activity
  on activity.datid = own.datid and activity.pid <> own.pid
where activity.state like 'idle in transaction%';
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `waiting_on_us` query
/// defined in `./test/hub/sql/waiting_on_us.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type WaitingOnUsRow {
  WaitingOnUsRow(pid: Int)
}

/// Wait for the other transaction to reach our lock before letting go.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn waiting_on_us(
  db: pog.Connection,
) -> Result(pog.Returned(WaitingOnUsRow), pog.QueryError) {
  let decoder = {
    use pid <- decode.field(0, decode.int)
    decode.success(WaitingOnUsRow(pid:))
  }

  "-- Wait for the other transaction to reach our lock before letting go.
select pid from pg_stat_get_activity(null)
where pg_backend_pid() = any(pg_blocking_pids(pid))
limit 1;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}
