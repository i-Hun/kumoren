//// This module contains the code to run the sql queries defined in
//// `./src/usage/read_limits/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/option.{type Option}
import pog

/// A row you get from running the `account_windows` query
/// defined in `./src/usage/read_limits/sql/account_windows.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type AccountWindowsRow {
  AccountWindowsRow(
    account: String,
    kind: String,
    limit_micro: Option(Int),
    used_micro: Int,
  )
}

/// For each of these accounts and each window, the period $2, today and this
/// month: what is used of it now, and its limit, if it has one.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn account_windows(
  db: pog.Connection,
  arg_1: List(String),
  arg_2: String,
) -> Result(pog.Returned(AccountWindowsRow), pog.QueryError) {
  let decoder = {
    use account <- decode.field(0, decode.string)
    use kind <- decode.field(1, decode.string)
    use limit_micro <- decode.field(2, decode.optional(decode.int))
    use used_micro <- decode.field(3, decode.int)
    decode.success(AccountWindowsRow(account:, kind:, limit_micro:, used_micro:))
  }

  "-- For each of these accounts and each window, the period $2, today and this
-- month: what is used of it now, and its limit, if it has one.
select
  a.account,
  w.kind,
  l.limit_micro,
  coalesce(t.used_micro, 0)::bigint as used_micro
from unnest($1::text[]) as a (account)
cross join unnest(array[$2::text, 'day', 'month']) as w (kind)
left join usage.cap l on l.account = a.account and l.period = w.kind
left join usage.share_total t
  on t.account = a.account
  and t.period = usage.window_key(w.kind, $2, now())
order by a.account, w.kind;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `list_caps` query
/// defined in `./src/usage/read_limits/sql/list_caps.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ListCapsRow {
  ListCapsRow(account: String, period: String, limit_micro: Int)
}

/// Every limit of a person or a team.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn list_caps(
  db: pog.Connection,
) -> Result(pog.Returned(ListCapsRow), pog.QueryError) {
  let decoder = {
    use account <- decode.field(0, decode.string)
    use period <- decode.field(1, decode.string)
    use limit_micro <- decode.field(2, decode.int)
    decode.success(ListCapsRow(account:, period:, limit_micro:))
  }

  "-- Every limit of a person or a team.
select account, period, limit_micro
from usage.cap
order by account, period;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `used_caps` query
/// defined in `./src/usage/read_limits/sql/used_caps.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type UsedCapsRow {
  UsedCapsRow(account: String, limit_micro: Int, used_micro: Int)
}

/// The limits of these accounts in the window $2 and what is used of each now,
/// counted as in read_caps of a reservation.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn used_caps(
  db: pog.Connection,
  arg_1: List(String),
  arg_2: String,
) -> Result(pog.Returned(UsedCapsRow), pog.QueryError) {
  let decoder = {
    use account <- decode.field(0, decode.string)
    use limit_micro <- decode.field(1, decode.int)
    use used_micro <- decode.field(2, decode.int)
    decode.success(UsedCapsRow(account:, limit_micro:, used_micro:))
  }

  "-- The limits of these accounts in the window $2 and what is used of each now,
-- counted as in read_caps of a reservation.
select
  l.account,
  l.limit_micro,
  coalesce(t.used_micro, 0)::bigint as used_micro
from usage.cap l
left join usage.share_total t
  on t.account = l.account
  and t.period = usage.window_key(l.period, $2, now())
where l.account = any($1::text[]) and l.period = $2;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
