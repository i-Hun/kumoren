//// This module contains the code to run the sql queries defined in
//// `./src/triggers/receive/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/option.{type Option}
import pog

/// The run of an event, unless the event was taken before.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn add_event(
  db: pog.Connection,
  arg_1: String,
  arg_2: Int,
  arg_3: Int,
  arg_4: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- The run of an event, unless the event was taken before.
insert into triggers.run (trigger_id, slot, planned_at, event)
values ($1, $2, to_timestamp($3::bigint), $4)
on conflict (trigger_id, slot) do nothing;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.int(arg_2))
  |> pog.parameter(pog.int(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `find_hook` query
/// defined in `./src/triggers/receive/sql/find_hook.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindHookRow {
  FindHookRow(
    check_kind: Option(String),
    check_header: String,
    salt: Option(String),
    only_field: String,
    only_values: List(String),
    paused: Bool,
    waiting: Int,
  )
}

/// A trigger that waits for events, with how many of its runs wait.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_hook(
  db: pog.Connection,
  t_id: String,
) -> Result(pog.Returned(FindHookRow), pog.QueryError) {
  let decoder = {
    use check_kind <- decode.field(0, decode.optional(decode.string))
    use check_header <- decode.field(1, decode.string)
    use salt <- decode.field(2, decode.optional(decode.string))
    use only_field <- decode.field(3, decode.string)
    use only_values <- decode.field(4, decode.list(decode.string))
    use paused <- decode.field(5, decode.bool)
    use waiting <- decode.field(6, decode.int)
    decode.success(FindHookRow(
      check_kind:,
      check_header:,
      salt:,
      only_field:,
      only_values:,
      paused:,
      waiting:,
    ))
  }

  "-- A trigger that waits for events, with how many of its runs wait.
select
  t.check_kind,
  coalesce(t.check_header, '') as check_header,
  t.salt,
  coalesce(t.only_field, '') as only_field,
  coalesce(t.only_values, '{}') as only_values,
  t.paused,
  (
    select count(*) from triggers.run r
    where r.trigger_id = t.id and r.state = 'due'
  ) as waiting
from triggers.trigger t
where t.id = $1 and t.removed_at is null and t.check_kind is not null;
"
  |> pog.query
  |> pog.parameter(pog.text(t_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
