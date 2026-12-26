//// This module contains the code to run the sql queries defined in
//// `./src/usage/read_budget/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `find_budget` query
/// defined in `./src/usage/read_budget/sql/find_budget.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindBudgetRow {
  FindBudgetRow(limit_micro: Int, reserved_micro: Int, settled_micro: Int)
}

/// The budget as the hub shows it.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_budget(
  db: pog.Connection,
  account: String,
  arg_2: String,
) -> Result(pog.Returned(FindBudgetRow), pog.QueryError) {
  let decoder = {
    use limit_micro <- decode.field(0, decode.int)
    use reserved_micro <- decode.field(1, decode.int)
    use settled_micro <- decode.field(2, decode.int)
    decode.success(FindBudgetRow(limit_micro:, reserved_micro:, settled_micro:))
  }

  "-- The budget as the hub shows it.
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

/// A row you get from running the `is_exhausted` query
/// defined in `./src/usage/read_budget/sql/is_exhausted.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type IsExhaustedRow {
  IsExhaustedRow(exhausted: Bool)
}

/// Whether no budget is left: that of the installation, or a limit of one of the
/// shares in this period, today or this month. What a share used is its total, as
/// in read_caps of a reservation.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn is_exhausted(
  db: pog.Connection,
  b_account: String,
  b_period: String,
  arg_3: List(String),
) -> Result(pog.Returned(IsExhaustedRow), pog.QueryError) {
  let decoder = {
    use exhausted <- decode.field(0, decode.bool)
    decode.success(IsExhaustedRow(exhausted:))
  }

  "-- Whether no budget is left: that of the installation, or a limit of one of the
-- shares in this period, today or this month. What a share used is its total, as
-- in read_caps of a reservation.
select (
  not exists (
    select 1 from usage.budget b
    where b.account = $1 and b.period = $2
      and b.limit_micro > b.reserved_micro + b.settled_micro
  )
  or exists (
    select 1 from usage.cap c
    where c.account = any($3::text[]) and c.period in ($2, 'day', 'month')
      and c.limit_micro <= coalesce((
        select t.used_micro
        from usage.share_total t
        where t.account = c.account
          and t.period = usage.window_key(c.period, $2, now())
      ), 0)
  )
) as exhausted;
"
  |> pog.query
  |> pog.parameter(pog.text(b_account))
  |> pog.parameter(pog.text(b_period))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
