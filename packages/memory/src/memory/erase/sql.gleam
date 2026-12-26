//// This module contains the code to run the sql queries defined in
//// `./src/memory/erase/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `current_revision` query
/// defined in `./src/memory/erase/sql/current_revision.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type CurrentRevisionRow {
  CurrentRevisionRow(record_id: String)
}

/// Hold this exact personal revision until its dependent write commits.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn current_revision(
  db: pog.Connection,
  person: String,
  record_id: String,
  arg_3: String,
) -> Result(pog.Returned(CurrentRevisionRow), pog.QueryError) {
  let decoder = {
    use record_id <- decode.field(0, decode.string)
    decode.success(CurrentRevisionRow(record_id:))
  }

  "-- Hold this exact personal revision until its dependent write commits.
select record_id from memory.record
where person = $1 and record_id = $2 and turn_id is null
  and updated_at = (nullif($3::text, '')::timestamp at time zone 'UTC')
for share;
"
  |> pog.query
  |> pog.parameter(pog.text(person))
  |> pog.parameter(pog.text(record_id))
  |> pog.parameter(pog.text(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `erase_records` query
/// defined in `./src/memory/erase/sql/erase_records.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type EraseRecordsRow {
  EraseRecordsRow(record_id: String)
}

/// The id of a record that an agent wrote is kept: it is not written again.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn erase_records(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(EraseRecordsRow), pog.QueryError) {
  let decoder = {
    use record_id <- decode.field(0, decode.string)
    decode.success(EraseRecordsRow(record_id:))
  }

  "-- The id of a record that an agent wrote is kept: it is not written again.
with gone as (
  delete from memory.record
  where record_id = any($1::text[])
  returning record_id, turn_id
),
kept as (
  insert into memory.deleted_record (record_id)
  select record_id from gone where turn_id is not null
  on conflict (record_id) do nothing
)
select record_id from gone;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `old_records` query
/// defined in `./src/memory/erase/sql/old_records.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type OldRecordsRow {
  OldRecordsRow(record_id: String)
}

/// Records that nobody has changed for this many days.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn old_records(
  db: pog.Connection,
  arg_1: Int,
  arg_2: Int,
) -> Result(pog.Returned(OldRecordsRow), pog.QueryError) {
  let decoder = {
    use record_id <- decode.field(0, decode.string)
    decode.success(OldRecordsRow(record_id:))
  }

  "-- Records that nobody has changed for this many days.
select record_id
from memory.record
where updated_at < clock_timestamp() - $1::int * interval '1 day'
order by record_id
limit $2 for update skip locked;
"
  |> pog.query
  |> pog.parameter(pog.int(arg_1))
  |> pog.parameter(pog.int(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `records_of_author` query
/// defined in `./src/memory/erase/sql/records_of_author.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type RecordsOfAuthorRow {
  RecordsOfAuthorRow(record_id: String)
}

/// Every record of this person, the copies that they gave to teams included.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn records_of_author(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(RecordsOfAuthorRow), pog.QueryError) {
  let decoder = {
    use record_id <- decode.field(0, decode.string)
    decode.success(RecordsOfAuthorRow(record_id:))
  }

  "-- Every record of this person, the copies that they gave to teams included.
select record_id
from memory.record
where author = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `records_of_turns` query
/// defined in `./src/memory/erase/sql/records_of_turns.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type RecordsOfTurnsRow {
  RecordsOfTurnsRow(record_id: String)
}

/// What the agent wrote down in these turns, and the copies of it in teams.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn records_of_turns(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(RecordsOfTurnsRow), pog.QueryError) {
  let decoder = {
    use record_id <- decode.field(0, decode.string)
    decode.success(RecordsOfTurnsRow(record_id:))
  }

  "-- What the agent wrote down in these turns, and the copies of it in teams.
select record_id
from memory.record
where turn_id = any($1::text[])
  or source_id in (
    select own.record_id from memory.record own
    where own.turn_id = any($1::text[])
  );
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
