//// A tool call can ask to wake its conversation once when a command ends
//// or prints a line. The hub watches the command and delivers the message.

import gleam/list
import gleam/option.{type Option, None}
import gleam/result
import pog
import storage
import triggers/wake/sql

/// Maximum number of open wakes across all conversations of one person.
pub const open_per_person = 8

/// Maximum wakes added to one conversation in 24 hours, including ended wakes.
pub const daily_per_session = 20

pub type Trouble {
  TooMany
  NotStored(storage.Failure)
}

pub type Wake {
  Wake(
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

/// Repeating an id keeps the original wake, even if it has ended.
pub fn add(
  db: pog.Connection,
  id id: String,
  person_id person_id: String,
  session_id session_id: String,
  sandbox_name sandbox_name: String,
  process process: Int,
  line line: String,
) -> Result(Nil, Trouble) {
  use tx <- storage.transaction(db, on_failure: NotStored)
  use _ <- result.try(stored(sql.lock_limits(tx, person_id, session_id)))
  use found <- result.try(
    stored(sql.count_wakes(tx, id, person_id, session_id)),
  )
  case found.rows {
    [sql.CountWakesRow(repeated: True, ..)] -> Ok(Nil)
    [row]
      if row.open_for_person >= open_per_person
      || row.recent_for_session >= daily_per_session
    -> Error(TooMany)
    [_] ->
      sql.add_wake(tx, id, person_id, session_id, sandbox_name, process, line)
      |> stored
      |> result.replace(Nil)
    _ -> Error(NotStored(storage.Defect("no wake count")))
  }
}

fn stored(query: Result(a, pog.QueryError)) -> Result(a, Trouble) {
  result.map_error(query, fn(error) { NotStored(storage.failure(error)) })
}

/// Up to 200 open wakes, unchecked first, then least recently checked.
pub fn open(db: pog.Connection) -> Result(List(Wake), storage.Failure) {
  use found <- result.map(
    sql.open_wakes(db) |> result.map_error(storage.failure),
  )
  use row <- list.map(found.rows)
  Wake(
    id: row.id,
    person_id: row.person_id,
    session_id: row.session_id,
    sandbox_name: row.sandbox_name,
    process: row.process,
    line: row.line,
    message: row.message,
    age_seconds: row.age_seconds,
  )
}

/// Mark an attempt before even a slow or failed look. False means it ended.
pub fn check(db: pog.Connection, id: String) -> Result(Bool, storage.Failure) {
  use checked <- result.map(
    sql.check_wake(db, id) |> result.map_error(storage.failure),
  )
  checked.count > 0
}

/// Check again just before delivery, after any external permission check.
pub fn open_for_delivery(
  db: pog.Connection,
  id: String,
) -> Result(Bool, storage.Failure) {
  use found <- result.map(
    sql.open_for_delivery(db, id) |> result.map_error(storage.failure),
  )
  found.count > 0
}

/// Keep the first message across retries. None means there is nothing to send.
pub fn fire(
  db: pog.Connection,
  id id: String,
  message message: String,
) -> Result(Option(String), storage.Failure) {
  use found <- result.map(
    sql.fire_wake(db, id, message) |> result.map_error(storage.failure),
  )
  case found.rows {
    [] -> None
    [row, ..] -> row.message
  }
}

/// End delivery and forget its text. A repeat cannot change the outcome.
pub fn end(
  db: pog.Connection,
  id id: String,
  outcome outcome: String,
) -> Result(Nil, storage.Failure) {
  sql.end_wake(db, id, outcome)
  |> result.replace(Nil)
  |> result.map_error(storage.failure)
}

/// Stop watching and forget pending messages when a person ends a turn.
pub fn stop(
  db: pog.Connection,
  session_id session_id: String,
) -> Result(Nil, storage.Failure) {
  sql.stop_wakes(db, session_id)
  |> result.replace(Nil)
  |> result.map_error(storage.failure)
}

/// End all open wakes from a restored database before the hub starts.
pub fn restore(db: pog.Connection) -> Result(Int, storage.Failure) {
  use ended <- result.map(
    sql.restore_wakes(db) |> result.map_error(storage.failure),
  )
  ended.count
}
