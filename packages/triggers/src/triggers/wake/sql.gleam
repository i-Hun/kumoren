//// This module contains the code to run the sql queries defined in
//// `./src/triggers/wake/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/option.{type Option}
import pog

/// Repeating the tool call leaves the first request alone, even after it ends.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn add_wake(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  arg_3: String,
  arg_4: String,
  arg_5: Int,
  arg_6: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Repeating the tool call leaves the first request alone, even after it ends.
insert into triggers.wake (id, person_id, session_id, sandbox_name, process, line)
values ($1, $2, $3, $4, $5, $6)
on conflict (id) do nothing;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.parameter(pog.int(arg_5))
  |> pog.parameter(pog.text(arg_6))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Count the attempt even if the launcher or the permission check fails.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn check_wake(
  db: pog.Connection,
  id: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Count the attempt even if the launcher or the permission check fails.
update triggers.wake set checked_at = clock_timestamp()
where id = $1 and ended_at is null;
"
  |> pog.query
  |> pog.parameter(pog.text(id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `count_wakes` query
/// defined in `./src/triggers/wake/sql/count_wakes.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type CountWakesRow {
  CountWakesRow(repeated: Bool, open_for_person: Int, recent_for_session: Int)
}

/// An ended wake still counts against the conversation's rolling day.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn count_wakes(
  db: pog.Connection,
  arg_1: String,
  person_id: String,
  session_id: String,
) -> Result(pog.Returned(CountWakesRow), pog.QueryError) {
  let decoder = {
    use repeated <- decode.field(0, decode.bool)
    use open_for_person <- decode.field(1, decode.int)
    use recent_for_session <- decode.field(2, decode.int)
    decode.success(CountWakesRow(
      repeated:,
      open_for_person:,
      recent_for_session:,
    ))
  }

  "-- An ended wake still counts against the conversation's rolling day.
select
  exists(select 1 from triggers.wake where id = $1) as repeated,
  (select count(*) from triggers.wake
   where person_id = $2 and ended_at is null) as open_for_person,
  (select count(*) from triggers.wake
   where session_id = $3 and created_at >= now() - interval '24 hours') as recent_for_session;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(person_id))
  |> pog.parameter(pog.text(session_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Keep the id for retries, but not the message.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn end_wake(
  db: pog.Connection,
  id: String,
  arg_2: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Keep the id for retries, but not the message.
update triggers.wake
set ended_at = now(), outcome = $2, message = null
where id = $1 and ended_at is null;
"
  |> pog.query
  |> pog.parameter(pog.text(id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `fire_wake` query
/// defined in `./src/triggers/wake/sql/fire_wake.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FireWakeRow {
  FireWakeRow(message: Option(String))
}

/// Every hub must send the same message, even when the command has moved on.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn fire_wake(
  db: pog.Connection,
  id: String,
  arg_2: String,
) -> Result(pog.Returned(FireWakeRow), pog.QueryError) {
  let decoder = {
    use message <- decode.field(0, decode.optional(decode.string))
    decode.success(FireWakeRow(message:))
  }

  "-- Every hub must send the same message, even when the command has moved on.
update triggers.wake
set message = coalesce(message, $2)
where id = $1 and ended_at is null
returning message;
"
  |> pog.query
  |> pog.parameter(pog.text(id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `lock_limits` query
/// defined in `./src/triggers/wake/sql/lock_limits.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LockLimitsRow {
  LockLimitsRow(locked: Int)
}

/// Take both locks before counting, so a waiter sees the preceding commit.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_limits(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
) -> Result(pog.Returned(LockLimitsRow), pog.QueryError) {
  let decoder = {
    use locked <- decode.field(0, decode.int)
    decode.success(LockLimitsRow(locked:))
  }

  "-- Take both locks before counting, so a waiter sees the preceding commit.
select 1 as locked
from pg_advisory_xact_lock(hashtextextended('triggers.wake.person/' || $1::text, 0)) as person,
     pg_advisory_xact_lock(hashtextextended('triggers.wake.session/' || $2::text, 0)) as session;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `open_for_delivery` query
/// defined in `./src/triggers/wake/sql/open_for_delivery.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type OpenForDeliveryRow {
  OpenForDeliveryRow(id: String)
}

/// Stop or erasure may have intervened while the hub checked permission.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn open_for_delivery(
  db: pog.Connection,
  id: String,
) -> Result(pog.Returned(OpenForDeliveryRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    decode.success(OpenForDeliveryRow(id:))
  }

  "-- Stop or erasure may have intervened while the hub checked permission.
select id from triggers.wake where id = $1 and ended_at is null;
"
  |> pog.query
  |> pog.parameter(pog.text(id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `open_wakes` query
/// defined in `./src/triggers/wake/sql/open_wakes.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type OpenWakesRow {
  OpenWakesRow(
    id: String,
    person_id: String,
    session_id: String,
    sandbox_name: String,
    process: Int,
    line: String,
    message: Option(String),
    age_seconds: Int,
  )
}

/// Include a wake with a message until its delivery has been settled.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn open_wakes(
  db: pog.Connection,
) -> Result(pog.Returned(OpenWakesRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    use person_id <- decode.field(1, decode.string)
    use session_id <- decode.field(2, decode.string)
    use sandbox_name <- decode.field(3, decode.string)
    use process <- decode.field(4, decode.int)
    use line <- decode.field(5, decode.string)
    use message <- decode.field(6, decode.optional(decode.string))
    use age_seconds <- decode.field(7, decode.int)
    decode.success(OpenWakesRow(
      id:,
      person_id:,
      session_id:,
      sandbox_name:,
      process:,
      line:,
      message:,
      age_seconds:,
    ))
  }

  "-- Include a wake with a message until its delivery has been settled.
select id, person_id, session_id, sandbox_name, process, line, message,
  floor(extract(epoch from clock_timestamp() - created_at))::bigint as age_seconds
from triggers.wake
where ended_at is null
order by checked_at nulls first, created_at, id
limit 200;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// The backed-up commands may already have woken their conversations.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn restore_wakes(
  db: pog.Connection,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- The backed-up commands may already have woken their conversations.
update triggers.wake
set ended_at = now(), outcome = 'restored', message = null
where ended_at is null;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A person's Stop covers both watching and pending delivery in this conversation.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn stop_wakes(
  db: pog.Connection,
  session_id: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A person's Stop covers both watching and pending delivery in this conversation.
update triggers.wake
set ended_at = now(), outcome = 'stopped', message = null
where session_id = $1 and ended_at is null;
"
  |> pog.query
  |> pog.parameter(pog.text(session_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
