//// What is written. Every change of a page holds its row lock, so two writers
//// never make the same version.

import gleam/bool
import gleam/list
import gleam/result
import pog
import storage
import wiki/merge.{type Fact, Fact}
import wiki/store/sql
import wiki_page as page

pub type Stopped {
  Missing
  Overtaken
  Exists(id: String)
  Deleted
  /// The page would hold too many statements.
  Full
  Broken(storage.Failure)
}

/// The most statements of a page.
pub const statement_limit = 100

pub type Claim {
  Claim(
    id: String,
    scope: String,
    kind: page.Kind,
    agent: String,
    title: String,
    digest: String,
  )
}

pub fn create(
  db: pog.Connection,
  wanted: Claim,
  statements: List(#(String, String)),
  person: String,
) -> Result(String, Stopped) {
  use tx <- transaction(db)
  use claimed <- result.try(claim(tx, wanted))
  use <- bool.guard(
    claimed.version > 0 && claimed.title != "",
    Error(Exists(claimed.id)),
  )
  let #(statements, _) = merge.by_person([], statements)
  use Nil <- result.map(add(tx, claimed.id, person, wanted.title, statements))
  claimed.id
}

pub fn record(
  db: pog.Connection,
  wanted: Claim,
  given: List(#(String, String)),
) -> Result(String, Stopped) {
  use tx <- transaction(db)
  use claimed <- result.try(claim(tx, wanted))
  use <- bool.guard(claimed.deleted, Error(Deleted))
  use current <- result.try(current(tx, claimed.id))
  use withdrawn <- result.try(run(sql.withdrawn(tx, claimed.id, "")))
  let withdrawn = list.map(withdrawn.rows, fn(row) { row.source })
  let next = merge.automatic(current, given, withdrawn:)
  use <- bool.guard(list.length(next) > statement_limit, Error(Full))
  case claimed.version > 0 && claimed.title != "" && next == current {
    True -> run(sql.confirm(tx, claimed.id)) |> result.replace(claimed.id)
    False ->
      add(tx, claimed.id, "", title(claimed, wanted), next)
      |> result.replace(claimed.id)
  }
}

pub fn collect(
  tx: pog.Connection,
  wanted: Claim,
  text: String,
  source: String,
  topic: String,
) -> Result(Bool, Stopped) {
  use claimed <- result.try(claim(tx, wanted))
  use <- bool.guard(claimed.deleted, Ok(False))
  use withdrawn <- result.try(run(sql.withdrawn(tx, claimed.id, source)))
  use <- bool.guard(withdrawn.rows != [], Ok(False))
  use current <- result.try(current(tx, claimed.id))
  use <- bool.guard(list.length(current) >= statement_limit, Ok(False))
  let next = merge.collected(current, Fact(text, source, False, topic))
  case next == current {
    True -> run(sql.confirm(tx, claimed.id)) |> result.replace(False)
    False ->
      add(tx, claimed.id, "", title(claimed, wanted), next)
      |> result.replace(True)
  }
}

// A page emptied by erasure keeps only its digest and version counter. All
// other pages keep their title, including a person's changes to it.
fn title(claimed: sql.ClaimPageRow, wanted: Claim) -> String {
  case claimed.title {
    "" -> wanted.title
    current -> current
  }
}

pub fn save(
  db: pog.Connection,
  id: String,
  scopes: List(String),
  seen: Int,
  title: String,
  given: List(#(String, String)),
  person: String,
) -> Result(Nil, Stopped) {
  use tx <- transaction(db)
  use locked <- result.try(lock(tx, id, scopes))
  use <- bool.guard(locked.version != seen, Error(Overtaken))
  use current <- result.try(current(tx, id))
  let #(next, withdrawn) = merge.by_person(current, given)
  case next == current && title == locked.title {
    True -> run(sql.confirm(tx, id)) |> result.replace(Nil)
    False -> {
      use _ <- result.try(run(sql.withdraw(tx, id, withdrawn)))
      add(tx, id, person, title, next)
    }
  }
}

pub fn delete(
  db: pog.Connection,
  id: String,
  scopes: List(String),
) -> Result(Nil, Stopped) {
  use tx <- transaction(db)
  use _ <- result.try(lock(tx, id, scopes))
  run(sql.drop_content(tx, id)) |> result.replace(Nil)
}

pub fn switch(
  db: pog.Connection,
  scope: String,
  enabled: Bool,
) -> Result(Nil, storage.Failure) {
  sql.switch(db, scope, enabled)
  |> result.map_error(storage.failure)
  |> result.replace(Nil)
}

fn claim(
  tx: pog.Connection,
  wanted: Claim,
) -> Result(sql.ClaimPageRow, Stopped) {
  let kind = page.kind_to_string(wanted.kind)
  let inserted =
    sql.claim_page(
      tx,
      wanted.id,
      wanted.scope,
      kind,
      wanted.agent,
      wanted.digest,
      wanted.title,
    )
  use inserted <- result.try(run(inserted))
  case inserted.rows {
    [row, ..] -> Ok(row)
    [] -> {
      let locked =
        sql.lock_subject(tx, wanted.scope, kind, wanted.agent, wanted.digest)
      use locked <- result.try(run(locked))
      use row <- result.map(
        list.first(locked.rows) |> result.replace_error(Missing),
      )
      sql.ClaimPageRow(row.id, row.title, row.version, row.deleted)
    }
  }
}

fn lock(
  tx: pog.Connection,
  id: String,
  scopes: List(String),
) -> Result(sql.LockPageRow, Stopped) {
  use found <- result.try(run(sql.lock_page(tx, id)))
  case found.rows {
    [row, ..] ->
      case !row.deleted && list.contains(scopes, row.scope) {
        True -> Ok(row)
        False -> Error(Missing)
      }
    [] -> Error(Missing)
  }
}

fn current(tx: pog.Connection, id: String) -> Result(List(Fact), Stopped) {
  use found <- result.map(run(sql.current(tx, id)))
  list.map(found.rows, fn(row) {
    Fact(row.text, row.source, row.by_person, row.topic)
  })
}

fn add(
  tx: pog.Connection,
  id: String,
  author: String,
  title: String,
  statements: List(Fact),
) -> Result(Nil, Stopped) {
  use added <- result.try(run(sql.add_version(tx, id, author, title)))
  use version <- result.try(
    list.first(added.rows) |> result.replace_error(Missing),
  )
  run(sql.add_statements(
    tx,
    id,
    version.number,
    list.map(statements, fn(one) { one.text }),
    list.map(statements, fn(one) { one.source }),
    list.map(statements, fn(one) { one.by_person }),
    list.map(statements, fn(one) { one.topic }),
  ))
  |> result.replace(Nil)
}

fn transaction(
  db: pog.Connection,
  work: fn(pog.Connection) -> Result(a, Stopped),
) -> Result(a, Stopped) {
  storage.transaction(db, on_failure: Broken, run: work)
}

fn run(done: Result(a, pog.QueryError)) -> Result(a, Stopped) {
  result.map_error(done, fn(error) { Broken(storage.failure(error)) })
}
