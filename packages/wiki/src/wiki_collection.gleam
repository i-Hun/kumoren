//// A pass leases one item. The lease is a fencing token, not the billing key:
//// another hub recovering the same item must ask for the same paid answer.

import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import pog
import storage
import wiki/collection/sql
import wiki_erasure

pub type Status {
  Status(
    paused: Bool,
    last_at: String,
    changes: Int,
    tokens: Int,
    pages: List(#(String, String)),
  )
}

pub type Job {
  Job(
    id: Int,
    key: String,
    lease: Int,
    person: String,
    source: String,
    text: String,
    record_id: String,
    revision: String,
  )
}

pub type Cursor {
  Cursor(person: String, revision: String, record_id: String)
}

fn scope(person: String) -> String {
  "personal/" <> person
}

fn person(scope: String) -> String {
  string.drop_start(scope, 9)
}

fn key(id: Int) -> String {
  "wiki-collection-" <> int.to_string(id)
}

pub fn status(
  db: pog.Connection,
  person: String,
) -> Result(Status, storage.Failure) {
  use found <- result.map(run(sql.status(db, scope(person))))
  case found.rows {
    [row, ..] -> {
      let pages =
        list.filter_map(found.rows, fn(one) {
          case one.page_id {
            "" -> Error(Nil)
            id -> Ok(#(id, one.title))
          }
        })
      Status(row.paused, row.last_at, row.changes, row.tokens, pages)
    }
    [] -> Status(False, "", 0, 0, [])
  }
}

pub fn pause(
  db: pog.Connection,
  person: String,
  paused: Bool,
) -> Result(Nil, storage.Failure) {
  run(sql.pause(db, scope(person), paused)) |> result.replace(Nil)
}

/// Only the authenticated person's original words, before attachment lines.
pub fn message(
  tx: pog.Connection,
  person: String,
  session_id: String,
  name: String,
  sequence: Int,
  text: String,
) -> Result(Nil, storage.Failure) {
  run(sql.message(tx, scope(person), session_id, sequence, name, text))
  |> result.replace(Nil)
}

/// Serialize a personal memory mutation with the keyset reader: an insert
/// committing out of timestamp order must not fall behind the cursor.
pub fn lock_memory(
  tx: pog.Connection,
  person: String,
) -> Result(Nil, storage.Failure) {
  run(sql.lock_scan(tx, scope(person))) |> result.replace(Nil)
}

pub fn scan(tx: pog.Connection) -> Result(Option(Cursor), storage.Failure) {
  use found <- result.map(run(sql.scan(tx)))
  case found.rows {
    [row, ..] -> Some(Cursor(person(row.scope), row.memory_time, row.memory_id))
    [] -> None
  }
}

pub fn advance(
  tx: pog.Connection,
  cursor: Cursor,
  screened: Option(String),
) -> Result(Nil, storage.Failure) {
  let Cursor(person:, revision:, record_id:) = cursor
  use _ <- result.try(run(sql.advance(tx, scope(person), revision, record_id)))
  case screened {
    None -> Ok(Nil)
    Some(text) ->
      run(sql.memory(tx, scope(person), record_id, revision, text))
      |> result.replace(Nil)
  }
}

pub fn claim(db: pog.Connection) -> Result(Option(Job), storage.Failure) {
  use found <- result.map(run(sql.claim(db)))
  case found.rows {
    [] -> None
    [row, ..] ->
      Some(Job(
        row.id,
        key(row.id),
        row.lease,
        person(row.scope),
        row.source,
        row.body,
        row.record_id,
        row.memory_revision,
      ))
  }
}

pub fn present(tx: pog.Connection, job: Job) -> Result(Bool, storage.Failure) {
  use found <- result.map(run(sql.lock_evidence(tx, job.id)))
  found.count == 1
}

pub fn active(db: pog.Connection, job: Job) -> Result(Bool, storage.Failure) {
  use found <- result.map(run(sql.active(db, job.id, job.lease)))
  found.count == 1
}

/// Switches and evidence stay locked through all page writes. An eraser
/// either sees every resulting page or has already removed the job.
pub fn finish(
  db: pog.Connection,
  job: Job,
  tokens: Int,
  save: fn(pog.Connection) -> Result(Int, storage.Failure),
) -> Result(Int, storage.Failure) {
  use tx <- storage.transaction(db, on_failure: fn(failure) { failure })
  use live <- result.try(active(tx, job))
  case live {
    False -> run(sql.release(tx, job.id, job.lease)) |> result.replace(0)
    True -> {
      use changes <- result.try(save(tx))
      run(sql.finish(tx, job.id, job.lease, changes, tokens))
      |> result.replace(changes)
    }
  }
}

/// Return the paid request ids to the caller for the same erasure transaction.
pub fn conversations(
  tx: pog.Connection,
  ids: List(String),
) -> Result(List(String), storage.Failure) {
  use gone <- result.try(run(sql.forget_sessions(tx, ids)))
  forget(tx, list.map(gone.rows, fn(row) { #(row.scope, row.source, row.id) }))
}

pub fn memories(
  tx: pog.Connection,
  ids: List(String),
) -> Result(List(String), storage.Failure) {
  use gone <- result.try(run(sql.forget_memories(tx, ids)))
  forget(tx, list.map(gone.rows, fn(row) { #(row.scope, row.source, row.id) }))
}

fn forget(
  tx: pog.Connection,
  gone: List(#(String, String, Int)),
) -> Result(List(String), storage.Failure) {
  let groups = list.group(gone, fn(row) { row.0 }) |> dict.to_list
  use Nil <- result.try(
    list.try_each(groups, fn(group) {
      wiki_erasure.personal_sources(
        tx,
        group.0,
        list.map(group.1, fn(row) { row.1 }),
      )
    }),
  )
  Ok(list.map(gone, fn(row) { key(row.2) }))
}

fn run(done: Result(a, pog.QueryError)) -> Result(a, storage.Failure) {
  result.map_error(done, storage.failure)
}
