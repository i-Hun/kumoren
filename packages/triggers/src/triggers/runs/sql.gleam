//// This module contains the code to run the sql queries defined in
//// `./src/triggers/runs/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/option.{type Option}
import pog

/// Written before the message is stored: an engine may claim its turn at once.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn bind_run(
  db: pog.Connection,
  trigger_id: String,
  arg_2: Int,
  arg_3: String,
  message: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Written before the message is stored: an engine may claim its turn at once.
update triggers.run
set session_id = $3, message = $4
where trigger_id = $1 and slot = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(trigger_id))
  |> pog.parameter(pog.int(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.text(message))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `delete_old` query
/// defined in `./src/triggers/runs/sql/delete_old.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn delete_old(
  db: pog.Connection,
  arg_1: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "delete from triggers.run
where state <> 'due' and ended_at < now() - make_interval(secs => $1::int);
"
  |> pog.query
  |> pog.parameter(pog.int(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A run that has ended stays as it is. The delivery may be further already than
/// what the sender of the run says of it, so what is there stays.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn end_run(
  db: pog.Connection,
  trigger_id: String,
  slot: Int,
  arg_3: String,
  arg_4: String,
  arg_5: String,
  arg_6: String,
  arg_7: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A run that has ended stays as it is. The delivery may be further already than
-- what the sender of the run says of it, so what is there stays.
update triggers.run
set state = $3, note = nullif($4, ''), conversation = nullif($5, ''), ended_at = now(),
  delivery = coalesce(delivery, nullif($6, '')),
  delivery_note = case when delivery is null then nullif($7, '') else delivery_note end
where trigger_id = $1 and slot = $2 and state = 'due';
"
  |> pog.query
  |> pog.parameter(pog.text(trigger_id))
  |> pog.parameter(pog.int(slot))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.parameter(pog.text(arg_5))
  |> pog.parameter(pog.text(arg_6))
  |> pog.parameter(pog.text(arg_7))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `failing` query
/// defined in `./src/triggers/runs/sql/failing.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FailingRow {
  FailingRow(seconds: Int)
}

/// A send that did not work. Returns for how many seconds it has not.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn failing(
  db: pog.Connection,
  trigger_id: String,
  slot: Int,
  arg_3: String,
) -> Result(pog.Returned(FailingRow), pog.QueryError) {
  let decoder = {
    use seconds <- decode.field(0, decode.int)
    decode.success(FailingRow(seconds:))
  }

  "-- A send that did not work. Returns for how many seconds it has not.
update triggers.run
set delivery = 'waiting', delivery_note = $3,
  failing_since = coalesce(failing_since, now())
where trigger_id = $1 and slot = $2
returning extract(epoch from now() - failing_since)::bigint as seconds;
"
  |> pog.query
  |> pog.parameter(pog.text(trigger_id))
  |> pog.parameter(pog.int(slot))
  |> pog.parameter(pog.text(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `history` query
/// defined in `./src/triggers/runs/sql/history.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type HistoryRow {
  HistoryRow(
    planned_at: Int,
    state: String,
    note: String,
    conversation: String,
    delivery: String,
    delivery_note: String,
  )
}

/// The newest runs of a trigger of this person. An empty text stands for none.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn history(
  db: pog.Connection,
  t_id: String,
  t_person_id: String,
) -> Result(pog.Returned(HistoryRow), pog.QueryError) {
  let decoder = {
    use planned_at <- decode.field(0, decode.int)
    use state <- decode.field(1, decode.string)
    use note <- decode.field(2, decode.string)
    use conversation <- decode.field(3, decode.string)
    use delivery <- decode.field(4, decode.string)
    use delivery_note <- decode.field(5, decode.string)
    decode.success(HistoryRow(
      planned_at:,
      state:,
      note:,
      conversation:,
      delivery:,
      delivery_note:,
    ))
  }

  "-- The newest runs of a trigger of this person. An empty text stands for none.
select
  extract(epoch from r.planned_at)::bigint as planned_at,
  r.state,
  coalesce(r.note, '') as note,
  coalesce(r.conversation, '') as conversation,
  coalesce(r.delivery, '') as delivery,
  coalesce(r.delivery_note, '') as delivery_note
from triggers.run r
join triggers.trigger t on t.id = r.trigger_id
where t.id = $1 and t.person_id = $2
order by r.planned_at desc
limit 100;
"
  |> pog.query
  |> pog.parameter(pog.text(t_id))
  |> pog.parameter(pog.text(t_person_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `list_due` query
/// defined in `./src/triggers/runs/sql/list_due.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ListDueRow {
  ListDueRow(
    trigger_id: String,
    slot: Int,
    planned_at: Int,
    late_seconds: Int,
    planned_wall: String,
    zone: String,
    person_id: String,
    team: String,
    name: String,
    prompt: String,
    conversation: String,
    event: String,
    script: String,
    report: String,
  )
}

/// Runs that wait to be sent, the longest unseen first, with what they need.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn list_due(
  db: pog.Connection,
) -> Result(pog.Returned(ListDueRow), pog.QueryError) {
  let decoder = {
    use trigger_id <- decode.field(0, decode.string)
    use slot <- decode.field(1, decode.int)
    use planned_at <- decode.field(2, decode.int)
    use late_seconds <- decode.field(3, decode.int)
    use planned_wall <- decode.field(4, decode.string)
    use zone <- decode.field(5, decode.string)
    use person_id <- decode.field(6, decode.string)
    use team <- decode.field(7, decode.string)
    use name <- decode.field(8, decode.string)
    use prompt <- decode.field(9, decode.string)
    use conversation <- decode.field(10, decode.string)
    use event <- decode.field(11, decode.string)
    use script <- decode.field(12, decode.string)
    use report <- decode.field(13, decode.string)
    decode.success(ListDueRow(
      trigger_id:,
      slot:,
      planned_at:,
      late_seconds:,
      planned_wall:,
      zone:,
      person_id:,
      team:,
      name:,
      prompt:,
      conversation:,
      event:,
      script:,
      report:,
    ))
  }

  "-- Runs that wait to be sent, the longest unseen first, with what they need.
with found as (
  select r.trigger_id, r.slot
  from triggers.run r
  where r.state = 'due'
  order by r.looked_at nulls first, r.planned_at
  limit 100
  for update skip locked
),
looked as (
  update triggers.run r
  set looked_at = now()
  from found
  where r.trigger_id = found.trigger_id and r.slot = found.slot
  returning r.trigger_id, r.slot, r.planned_at, r.event
)
select
  l.trigger_id,
  l.slot,
  extract(epoch from l.planned_at)::bigint as planned_at,
  extract(epoch from now() - l.planned_at)::bigint as late_seconds,
  to_char(
    l.planned_at at time zone coalesce(t.zone, 'UTC'), 'YYYY-MM-DD HH24:MI'
  ) as planned_wall,
  coalesce(t.zone, 'UTC') as zone,
  t.person_id,
  coalesce(t.team, '') as team,
  t.name,
  t.prompt,
  coalesce(t.conversation, '') as conversation,
  coalesce(l.event, '') as event,
  coalesce(t.script, '') as script,
  t.report
from looked l
join triggers.trigger t on t.id = l.trigger_id;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `report_of` query
/// defined in `./src/triggers/runs/sql/report_of.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ReportOfRow {
  ReportOfRow(name: String, report: String, team: String)
}

/// What the delivery of a run needs from its trigger. An empty team stands for
/// none.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn report_of(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(ReportOfRow), pog.QueryError) {
  let decoder = {
    use name <- decode.field(0, decode.string)
    use report <- decode.field(1, decode.string)
    use team <- decode.field(2, decode.string)
    decode.success(ReportOfRow(name:, report:, team:))
  }

  "-- What the delivery of a run needs from its trigger. An empty team stands for
-- none.
select name, report, coalesce(team, '') as team
from triggers.trigger
where id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `scripts_of` query
/// defined in `./src/triggers/runs/sql/scripts_of.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ScriptsOfRow {
  ScriptsOfRow(
    trigger_id: String,
    slot: Int,
    message: Option(String),
    script: Option(String),
  )
}

/// The run identifies the request even when two events have the same body.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn scripts_of(
  db: pog.Connection,
  r_session_id: String,
) -> Result(pog.Returned(ScriptsOfRow), pog.QueryError) {
  let decoder = {
    use trigger_id <- decode.field(0, decode.string)
    use slot <- decode.field(1, decode.int)
    use message <- decode.field(2, decode.optional(decode.string))
    use script <- decode.field(3, decode.optional(decode.string))
    decode.success(ScriptsOfRow(trigger_id:, slot:, message:, script:))
  }

  "-- The run identifies the request even when two events have the same body.
select r.trigger_id, r.slot, r.message, t.script
from triggers.run r
join triggers.trigger t on t.id = r.trigger_id
where r.session_id = $1 and r.message is not null and t.script is not null;
"
  |> pog.query
  |> pog.parameter(pog.text(r_session_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// What became of the message to the chat. An empty note stands for none.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn set_delivery(
  db: pog.Connection,
  trigger_id: String,
  arg_2: Int,
  arg_3: String,
  arg_4: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- What became of the message to the chat. An empty note stands for none.
update triggers.run
set delivery = $3, delivery_note = nullif($4, '')
where trigger_id = $1 and slot = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(trigger_id))
  |> pog.parameter(pog.int(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
