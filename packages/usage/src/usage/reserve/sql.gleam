//// This module contains the code to run the sql queries defined in
//// `./src/usage/reserve/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `find_reservation` query
/// defined in `./src/usage/reserve/sql/find_reservation.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindReservationRow {
  FindReservationRow(
    turn_id: String,
    account: String,
    period: String,
    route: String,
    request_digest: String,
    price_version: String,
    maximum_micro: Int,
  )
}

/// A replay is explained by the reservation stored under this request id. The
/// limits of the turn are not stored, so only the written fields are compared.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_reservation(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(FindReservationRow), pog.QueryError) {
  let decoder = {
    use turn_id <- decode.field(0, decode.string)
    use account <- decode.field(1, decode.string)
    use period <- decode.field(2, decode.string)
    use route <- decode.field(3, decode.string)
    use request_digest <- decode.field(4, decode.string)
    use price_version <- decode.field(5, decode.string)
    use maximum_micro <- decode.field(6, decode.int)
    decode.success(FindReservationRow(
      turn_id:,
      account:,
      period:,
      route:,
      request_digest:,
      price_version:,
      maximum_micro:,
    ))
  }

  "-- A replay is explained by the reservation stored under this request id. The
-- limits of the turn are not stored, so only the written fields are compared.
select
  turn_id,
  account,
  period,
  route,
  request_digest,
  price_version,
  maximum_micro
from usage.reservation
where request_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `hold_budget` query
/// defined in `./src/usage/reserve/sql/hold_budget.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type HoldBudgetRow {
  HoldBudgetRow(account: String, commit_mode: String)
}

/// Adds the maximum of a new reservation to what the budget holds, if it fits
/// under the limit. After a wait for the row the condition sees its new values.
/// The commit does not wait for the disk; `hold` in postgres.gleam says why.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn hold_budget(
  db: pog.Connection,
  account: String,
  period: String,
  arg_3: Int,
) -> Result(pog.Returned(HoldBudgetRow), pog.QueryError) {
  let decoder = {
    use account <- decode.field(0, decode.string)
    use commit_mode <- decode.field(1, decode.string)
    decode.success(HoldBudgetRow(account:, commit_mode:))
  }

  "-- Adds the maximum of a new reservation to what the budget holds, if it fits
-- under the limit. After a wait for the row the condition sees its new values.
-- The commit does not wait for the disk; `hold` in postgres.gleam says why.
update usage.budget
set reserved_micro = reserved_micro + $3
where account = $1 and period = $2
  and reserved_micro + settled_micro + $3 <= limit_micro
returning account, set_config('synchronous_commit', 'off', true) as commit_mode;
"
  |> pog.query
  |> pog.parameter(pog.text(account))
  |> pog.parameter(pog.text(period))
  |> pog.parameter(pog.int(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Stores a reservation that is not sent yet. The primary key refuses a second
/// one under the same request id.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn insert_reservation(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  arg_3: String,
  arg_4: String,
  arg_5: String,
  arg_6: String,
  arg_7: String,
  arg_8: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Stores a reservation that is not sent yet. The primary key refuses a second
-- one under the same request id.
insert into usage.reservation (
  request_id,
  turn_id,
  account,
  period,
  route,
  request_digest,
  price_version,
  maximum_micro,
  state
)
values ($1, $2, $3, $4, $5, $6, $7, $8, 'reserved');
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.parameter(pog.text(arg_5))
  |> pog.parameter(pog.text(arg_6))
  |> pog.parameter(pog.text(arg_7))
  |> pog.parameter(pog.int(arg_8))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// The accounts that a new reservation counts for.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn insert_shares(
  db: pog.Connection,
  arg_1: String,
  arg_2: List(String),
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- The accounts that a new reservation counts for.
insert into usage.share (request_id, account)
select $1, unnest($2::text[]);
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Creates the turn row on its first reservation and locks it until commit.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_turn(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Creates the turn row on its first reservation and locks it until commit.
insert into usage.turn (turn_id)
values ($1)
on conflict (turn_id) do update set turn_id = excluded.turn_id;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `read_budget` query
/// defined in `./src/usage/reserve/sql/read_budget.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ReadBudgetRow {
  ReadBudgetRow(limit_micro: Int, reserved_micro: Int, settled_micro: Int)
}

/// Explains a refusal, so it takes no lock.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn read_budget(
  db: pog.Connection,
  account: String,
  arg_2: String,
) -> Result(pog.Returned(ReadBudgetRow), pog.QueryError) {
  let decoder = {
    use limit_micro <- decode.field(0, decode.int)
    use reserved_micro <- decode.field(1, decode.int)
    use settled_micro <- decode.field(2, decode.int)
    decode.success(ReadBudgetRow(limit_micro:, reserved_micro:, settled_micro:))
  }

  "-- Explains a refusal, so it takes no lock.
select limit_micro, reserved_micro, settled_micro
from usage.budget
where account = $1 and period = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(account))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `read_caps` query
/// defined in `./src/usage/reserve/sql/read_caps.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ReadCapsRow {
  ReadCapsRow(account: String, limit_micro: Int, used_micro: Int)
}

/// The limits of the shares of the new reservation $2 with what their
/// reservations hold, this one too. Each limit reads the one total of its window:
/// the period, or the day or month of the reservation. The totals are locked
/// since the shares were written. The limits are not: a change of a limit reads
/// no total, so whatever the timing, it is the same as if it came before or after
/// the whole reservation.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn read_caps(
  db: pog.Connection,
  arg_1: List(String),
  r_equest_id: String,
) -> Result(pog.Returned(ReadCapsRow), pog.QueryError) {
  let decoder = {
    use account <- decode.field(0, decode.string)
    use limit_micro <- decode.field(1, decode.int)
    use used_micro <- decode.field(2, decode.int)
    decode.success(ReadCapsRow(account:, limit_micro:, used_micro:))
  }

  "-- The limits of the shares of the new reservation $2 with what their
-- reservations hold, this one too. Each limit reads the one total of its window:
-- the period, or the day or month of the reservation. The totals are locked
-- since the shares were written. The limits are not: a change of a limit reads
-- no total, so whatever the timing, it is the same as if it came before or after
-- the whole reservation.
select c.account, c.limit_micro, t.used_micro
from usage.reservation r
join usage.cap c
  on c.account = any($1::text[]) and c.period in (r.period, 'day', 'month')
join usage.share_total t
  on t.account = c.account
  and t.period = usage.window_key(c.period, r.period, r.created_at)
where r.request_id = $2
order by c.account, c.period;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.parameter(pog.text(r_equest_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `turn_used` query
/// defined in `./src/usage/reserve/sql/turn_used.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type TurnUsedRow {
  TurnUsedRow(used_micro: Int, requests: Int)
}

/// What the turn already holds: a settled reservation counts its cost, or its
/// maximum when no charge explains it; a sent or a reserved one counts its
/// maximum. A released one counts nothing, neither money nor a request.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn turn_used(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(TurnUsedRow), pog.QueryError) {
  let decoder = {
    use used_micro <- decode.field(0, decode.int)
    use requests <- decode.field(1, decode.int)
    decode.success(TurnUsedRow(used_micro:, requests:))
  }

  "-- What the turn already holds: a settled reservation counts its cost, or its
-- maximum when no charge explains it; a sent or a reserved one counts its
-- maximum. A released one counts nothing, neither money nor a request.
select
  coalesce(sum(
    case
      when r.state = 'settled' then coalesce(c.cost_micro, r.maximum_micro)
      when r.state in ('reserved', 'sent') then r.maximum_micro
      else 0
    end
  ), 0)::bigint as used_micro,
  count(*) filter (where r.state <> 'released') as requests
from usage.reservation r
left join usage.charge c on c.request_id = r.request_id
where r.turn_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
