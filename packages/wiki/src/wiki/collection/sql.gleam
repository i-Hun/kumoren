//// This module contains the code to run the sql queries defined in
//// `./src/wiki/collection/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `active` query
/// defined in `./src/wiki/collection/sql/active.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ActiveRow {
  ActiveRow(id: Int)
}

/// Runs the `active` query
/// defined in `./src/wiki/collection/sql/active.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn active(
  db: pog.Connection,
  e_id: Int,
  e_lease: Int,
) -> Result(pog.Returned(ActiveRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.int)
    decode.success(ActiveRow(id:))
  }

  "select e.id from wiki.evidence e join wiki.switch s on e.scope = s.scope
join wiki.switch i on i.scope = 'installation'
where e.id = $1 and e.lease = $2 and e.body <> '' and e.available_at > clock_timestamp()
  and s.enabled and not s.paused and i.enabled
for share of i, s for update of e;
"
  |> pog.query
  |> pog.parameter(pog.int(e_id))
  |> pog.parameter(pog.int(e_lease))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `advance` query
/// defined in `./src/wiki/collection/sql/advance.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn advance(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  memory_id: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "update wiki.switch set scanned_at = clock_timestamp(), memory_time = $2, memory_id = $3
where scope = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(memory_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `claim` query
/// defined in `./src/wiki/collection/sql/claim.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ClaimRow {
  ClaimRow(
    id: Int,
    scope: String,
    source: String,
    body: String,
    lease: Int,
    record_id: String,
    memory_revision: String,
  )
}

/// Do not overtake a paid call on a different hub for this person.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn claim(
  db: pog.Connection,
) -> Result(pog.Returned(ClaimRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.int)
    use scope <- decode.field(1, decode.string)
    use source <- decode.field(2, decode.string)
    use body <- decode.field(3, decode.string)
    use lease <- decode.field(4, decode.int)
    use record_id <- decode.field(5, decode.string)
    use memory_revision <- decode.field(6, decode.string)
    decode.success(ClaimRow(
      id:,
      scope:,
      source:,
      body:,
      lease:,
      record_id:,
      memory_revision:,
    ))
  }

  "-- Do not overtake a paid call on a different hub for this person.
with candidate as (
  select e.id from wiki.evidence e join wiki.switch s on s.scope = e.scope
  where e.body <> '' and e.available_at <= now() and s.enabled and not s.paused
    and exists (select 1 from wiki.switch where scope = 'installation' and enabled)
    and not exists (select 1 from wiki.evidence earlier
                    where earlier.scope = e.scope and earlier.body <> '' and earlier.id < e.id)
  order by e.available_at, e.id limit 1 for update of e skip locked
)
update wiki.evidence e set lease = lease + 1, available_at = clock_timestamp() + interval '5 minutes'
from candidate where e.id = candidate.id
returning e.id, e.scope, e.source, e.body, e.lease, e.record_id, e.memory_revision;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `finish` query
/// defined in `./src/wiki/collection/sql/finish.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn finish(
  db: pog.Connection,
  id: Int,
  lease: Int,
  arg_3: Int,
  tokens: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "with finished as (
  update wiki.evidence set body = '' where id = $1 and lease = $2 returning scope
)
update wiki.switch set last_at = clock_timestamp(), last_evidence = $1, changes = $3, tokens = $4
where scope in (select scope from finished);
"
  |> pog.query
  |> pog.parameter(pog.int(id))
  |> pog.parameter(pog.int(lease))
  |> pog.parameter(pog.int(arg_3))
  |> pog.parameter(pog.int(tokens))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `forget_memories` query
/// defined in `./src/wiki/collection/sql/forget_memories.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ForgetMemoriesRow {
  ForgetMemoriesRow(scope: String, source: String, id: Int)
}

/// Runs the `forget_memories` query
/// defined in `./src/wiki/collection/sql/forget_memories.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn forget_memories(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(ForgetMemoriesRow), pog.QueryError) {
  let decoder = {
    use scope <- decode.field(0, decode.string)
    use source <- decode.field(1, decode.string)
    use id <- decode.field(2, decode.int)
    decode.success(ForgetMemoriesRow(scope:, source:, id:))
  }

  "delete from wiki.evidence where record_id <> '' and record_id = any($1::text[])
returning scope, source, id;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `forget_sessions` query
/// defined in `./src/wiki/collection/sql/forget_sessions.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ForgetSessionsRow {
  ForgetSessionsRow(scope: String, source: String, id: Int)
}

/// Runs the `forget_sessions` query
/// defined in `./src/wiki/collection/sql/forget_sessions.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn forget_sessions(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(ForgetSessionsRow), pog.QueryError) {
  let decoder = {
    use scope <- decode.field(0, decode.string)
    use source <- decode.field(1, decode.string)
    use id <- decode.field(2, decode.int)
    decode.success(ForgetSessionsRow(scope:, source:, id:))
  }

  "delete from wiki.evidence where session_id <> '' and session_id = any($1::text[])
returning scope, source, id;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `lock_evidence` query
/// defined in `./src/wiki/collection/sql/lock_evidence.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LockEvidenceRow {
  LockEvidenceRow(id: Int)
}

/// Even an answer arriving during a pause is useful on resume. A deletion,
/// however, must also fence the saving of the paid model's replay data.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_evidence(
  db: pog.Connection,
  id: Int,
) -> Result(pog.Returned(LockEvidenceRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.int)
    decode.success(LockEvidenceRow(id:))
  }

  "-- Even an answer arriving during a pause is useful on resume. A deletion,
-- however, must also fence the saving of the paid model's replay data.
select id from wiki.evidence where id = $1 for update;
"
  |> pog.query
  |> pog.parameter(pog.int(id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `lock_scan` query
/// defined in `./src/wiki/collection/sql/lock_scan.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LockScanRow {
  LockScanRow(scope: String)
}

/// Runs the `lock_scan` query
/// defined in `./src/wiki/collection/sql/lock_scan.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_scan(
  db: pog.Connection,
  scope: String,
) -> Result(pog.Returned(LockScanRow), pog.QueryError) {
  let decoder = {
    use scope <- decode.field(0, decode.string)
    decode.success(LockScanRow(scope:))
  }

  "select scope from wiki.switch where scope = $1 for no key update;
"
  |> pog.query
  |> pog.parameter(pog.text(scope))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `memory` query
/// defined in `./src/wiki/collection/sql/memory.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn memory(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  arg_3: String,
  arg_4: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "insert into wiki.evidence(scope, record_id, source, body, memory_revision)
values ($1, $2, left($3::text, 10) || ' memory:' || $2::text, $4, $3)
on conflict (scope, session_id, sequence, record_id) do nothing;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `message` query
/// defined in `./src/wiki/collection/sql/message.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn message(
  db: pog.Connection,
  scope: String,
  arg_2: String,
  arg_3: Int,
  arg_4: String,
  arg_5: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "insert into wiki.evidence(scope, session_id, sequence, source, body)
select scope, $2, $3, to_char(clock_timestamp() at time zone 'UTC', 'YYYY-MM-DD')
       || ' conversation:' || $4::text || ':' || $3::bigint::text, $5
from wiki.switch where scope = $1 and enabled
  and exists (select 1 from wiki.switch where scope = 'installation' and enabled)
on conflict (scope, session_id, sequence, record_id) do nothing;
"
  |> pog.query
  |> pog.parameter(pog.text(scope))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.int(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.parameter(pog.text(arg_5))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `pause` query
/// defined in `./src/wiki/collection/sql/pause.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn pause(
  db: pog.Connection,
  arg_1: String,
  arg_2: Bool,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "insert into wiki.switch (scope, enabled, paused) values ($1, false, $2)
on conflict (scope) do update set paused = excluded.paused;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.bool(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `release` query
/// defined in `./src/wiki/collection/sql/release.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn release(
  db: pog.Connection,
  id: Int,
  lease: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "update wiki.evidence set available_at = clock_timestamp(), lease = lease + 1
where id = $1 and lease = $2 and body <> '';
"
  |> pog.query
  |> pog.parameter(pog.int(id))
  |> pog.parameter(pog.int(lease))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `scan` query
/// defined in `./src/wiki/collection/sql/scan.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ScanRow {
  ScanRow(scope: String, memory_time: String, memory_id: String)
}

/// Runs the `scan` query
/// defined in `./src/wiki/collection/sql/scan.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn scan(
  db: pog.Connection,
) -> Result(pog.Returned(ScanRow), pog.QueryError) {
  let decoder = {
    use scope <- decode.field(0, decode.string)
    use memory_time <- decode.field(1, decode.string)
    use memory_id <- decode.field(2, decode.string)
    decode.success(ScanRow(scope:, memory_time:, memory_id:))
  }

  "select scope, memory_time, memory_id from wiki.switch
where scope like 'personal/%' and enabled and not paused
  and exists (select 1 from wiki.switch where scope = 'installation' and enabled)
order by scanned_at nulls first, scope limit 1 for no key update skip locked;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `status` query
/// defined in `./src/wiki/collection/sql/status.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type StatusRow {
  StatusRow(
    paused: Bool,
    last_at: String,
    changes: Int,
    tokens: Int,
    page_id: String,
    title: String,
  )
}

/// Resolve titles and access in the same snapshot. A page can have several
/// excerpts from the run, but only its current automatic citations count.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn status(
  db: pog.Connection,
  s_cope: String,
) -> Result(pog.Returned(StatusRow), pog.QueryError) {
  let decoder = {
    use paused <- decode.field(0, decode.bool)
    use last_at <- decode.field(1, decode.string)
    use changes <- decode.field(2, decode.int)
    use tokens <- decode.field(3, decode.int)
    use page_id <- decode.field(4, decode.string)
    use title <- decode.field(5, decode.string)
    decode.success(StatusRow(
      paused:,
      last_at:,
      changes:,
      tokens:,
      page_id:,
      title:,
    ))
  }

  "-- Resolve titles and access in the same snapshot. A page can have several
-- excerpts from the run, but only its current automatic citations count.
select s.paused, coalesce(to_char(s.last_at at time zone 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"'), '') as last_at,
       s.changes, s.tokens, coalesce(changed.id, '') as page_id, coalesce(changed.title, '') as title
from wiki.switch s
left join lateral (
  select distinct p.id, p.title
  from wiki.evidence e
  join wiki.statement f on f.source = e.source and not f.by_person and f.topic <> ''
  join wiki.page p on p.id = f.page_id and p.version = f.number and p.scope = e.scope
  where e.id = s.last_evidence and e.scope = s.scope and s.changes > 0
    and not p.deleted and p.title <> '' and p.agent = '' and s.enabled
    and exists (select 1 from wiki.switch where scope = 'installation' and enabled)
) changed on true
where s.scope = $1
order by lower(changed.title), changed.id;
"
  |> pog.query
  |> pog.parameter(pog.text(s_cope))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
