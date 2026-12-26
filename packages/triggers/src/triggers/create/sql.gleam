//// This module contains the code to run the sql queries defined in
//// `./src/triggers/create/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A new trigger. An empty text stands for none, and a time of 0 for no time.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn add_trigger(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  arg_3: String,
  arg_4: String,
  arg_5: String,
  arg_6: String,
  arg_7: String,
  arg_8: String,
  arg_9: Int,
  arg_10: Int,
  arg_11: String,
  arg_12: String,
  arg_13: String,
  arg_14: String,
  arg_15: String,
  arg_16: List(String),
  arg_17: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A new trigger. An empty text stands for none, and a time of 0 for no time.
insert into triggers.trigger (
  id, person_id, team, name, prompt, conversation, cron, zone, next_at, next_wall,
  check_kind, check_header, salt, script, only_field, only_values, report
)
values (
  $1, $2, nullif($3, ''), $4, $5, nullif($6, ''), nullif($7, ''),
  nullif($8, ''), to_timestamp(nullif($9::bigint, 0)), nullif($10::bigint, 0),
  nullif($11, ''), nullif($12, ''), nullif($13, ''), nullif($14, ''),
  nullif($15, ''), nullif($16::text[], '{}'), $17
)
on conflict (id) do nothing;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.parameter(pog.text(arg_5))
  |> pog.parameter(pog.text(arg_6))
  |> pog.parameter(pog.text(arg_7))
  |> pog.parameter(pog.text(arg_8))
  |> pog.parameter(pog.int(arg_9))
  |> pog.parameter(pog.int(arg_10))
  |> pog.parameter(pog.text(arg_11))
  |> pog.parameter(pog.text(arg_12))
  |> pog.parameter(pog.text(arg_13))
  |> pog.parameter(pog.text(arg_14))
  |> pog.parameter(pog.text(arg_15))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_16))
  |> pog.parameter(pog.text(arg_17))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `count_triggers` query
/// defined in `./src/triggers/create/sql/count_triggers.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type CountTriggersRow {
  CountTriggersRow(count: Int)
}

/// Those that can still start: not removed, with a time to come or events.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn count_triggers(
  db: pog.Connection,
  person_id: String,
) -> Result(pog.Returned(CountTriggersRow), pog.QueryError) {
  let decoder = {
    use count <- decode.field(0, decode.int)
    decode.success(CountTriggersRow(count:))
  }

  "-- Those that can still start: not removed, with a time to come or events.
select count(*) as count
from triggers.trigger
where person_id = $1 and removed_at is null
  and (next_at is not null or check_kind is not null);
"
  |> pog.query
  |> pog.parameter(pog.text(person_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `lock_person` query
/// defined in `./src/triggers/create/sql/lock_person.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LockPersonRow {
  LockPersonRow(locked: Int)
}

/// One creation of a person at a time, so the limit holds.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_person(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(LockPersonRow), pog.QueryError) {
  let decoder = {
    use locked <- decode.field(0, decode.int)
    decode.success(LockPersonRow(locked:))
  }

  "-- One creation of a person at a time, so the limit holds.
select 1 as locked
from pg_advisory_xact_lock(hashtextextended('triggers.person/' || $1::text, 0));
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
