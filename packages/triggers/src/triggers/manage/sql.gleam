//// This module contains the code to run the sql queries defined in
//// `./src/triggers/manage/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `list_triggers` query
/// defined in `./src/triggers/manage/sql/list_triggers.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ListTriggersRow {
  ListTriggersRow(
    id: String,
    team: String,
    name: String,
    prompt: String,
    conversation: String,
    cron: String,
    zone: String,
    next_at: Int,
    paused: Bool,
    check_kind: String,
    check_header: String,
    script: String,
    only_field: String,
    only_values: List(String),
    report: String,
  )
}

/// The triggers of a person, the newest first. An empty text stands for none, and
/// a time of 0 for nothing left to start.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn list_triggers(
  db: pog.Connection,
  person_id: String,
  arg_2: String,
) -> Result(pog.Returned(ListTriggersRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    use team <- decode.field(1, decode.string)
    use name <- decode.field(2, decode.string)
    use prompt <- decode.field(3, decode.string)
    use conversation <- decode.field(4, decode.string)
    use cron <- decode.field(5, decode.string)
    use zone <- decode.field(6, decode.string)
    use next_at <- decode.field(7, decode.int)
    use paused <- decode.field(8, decode.bool)
    use check_kind <- decode.field(9, decode.string)
    use check_header <- decode.field(10, decode.string)
    use script <- decode.field(11, decode.string)
    use only_field <- decode.field(12, decode.string)
    use only_values <- decode.field(13, decode.list(decode.string))
    use report <- decode.field(14, decode.string)
    decode.success(ListTriggersRow(
      id:,
      team:,
      name:,
      prompt:,
      conversation:,
      cron:,
      zone:,
      next_at:,
      paused:,
      check_kind:,
      check_header:,
      script:,
      only_field:,
      only_values:,
      report:,
    ))
  }

  "-- The triggers of a person, the newest first. An empty text stands for none, and
-- a time of 0 for nothing left to start.
select
  id,
  coalesce(team, '') as team,
  name,
  prompt,
  coalesce(conversation, '') as conversation,
  coalesce(cron, '') as cron,
  coalesce(zone, '') as zone,
  coalesce(extract(epoch from next_at)::bigint, 0) as next_at,
  paused,
  coalesce(check_kind, '') as check_kind,
  coalesce(check_header, '') as check_header,
  coalesce(script, '') as script,
  coalesce(only_field, '') as only_field,
  coalesce(only_values, '{}') as only_values,
  report
from triggers.trigger
where person_id = $1 and removed_at is null and ($2 = '' or id = $2)
order by created_at desc, id;
"
  |> pog.query
  |> pog.parameter(pog.text(person_id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `pause_every` query
/// defined in `./src/triggers/manage/sql/pause_every.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn pause_every(
  db: pog.Connection,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "update triggers.trigger
set paused = true
where not paused and removed_at is null
  and (next_at is not null or check_kind is not null);
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `pause_trigger` query
/// defined in `./src/triggers/manage/sql/pause_trigger.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn pause_trigger(
  db: pog.Connection,
  id: String,
  person_id: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "update triggers.trigger
set paused = true
where id = $1 and person_id = $2 and removed_at is null;
"
  |> pog.query
  |> pog.parameter(pog.text(id))
  |> pog.parameter(pog.text(person_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs that were not sent yet do not start once their trigger is stopped.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn refuse_waiting(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Runs that were not sent yet do not start once their trigger is stopped.
update triggers.run
set state = 'refused', note = 'stopped', ended_at = now()
where state = 'due' and ($1 = '' or trigger_id = $1);
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A repeat changes nothing and still finds it.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn remove_trigger(
  db: pog.Connection,
  id: String,
  arg_2: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A repeat changes nothing and still finds it.
update triggers.trigger
set removed_at = coalesce(removed_at, now()), next_at = null
where id = $1 and person_id = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Goes on from the next time after now: what passed while paused does not start.
/// A time of 0 is for one that waits for events.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn resume_trigger(
  db: pog.Connection,
  id: String,
  person_id: String,
  arg_3: Int,
  arg_4: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Goes on from the next time after now: what passed while paused does not start.
-- A time of 0 is for one that waits for events.
update triggers.trigger
set paused = false, next_at = to_timestamp(nullif($3::bigint, 0)),
  next_wall = nullif($4::bigint, 0)
where id = $1 and person_id = $2 and removed_at is null
  and (next_at is not null or check_kind is not null);
"
  |> pog.query
  |> pog.parameter(pog.text(id))
  |> pog.parameter(pog.text(person_id))
  |> pog.parameter(pog.int(arg_3))
  |> pog.parameter(pog.int(arg_4))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
