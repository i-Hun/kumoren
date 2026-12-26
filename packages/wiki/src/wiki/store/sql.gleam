//// This module contains the code to run the sql queries defined in
//// `./src/wiki/store/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/time/timestamp.{type Timestamp}
import pog

/// Runs the `add_statements` query
/// defined in `./src/wiki/store/sql/add_statements.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn add_statements(
  db: pog.Connection,
  arg_1: String,
  arg_2: Int,
  arg_3: List(String),
  arg_4: List(String),
  arg_5: List(Bool),
  arg_6: List(String),
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "insert into wiki.statement (page_id, number, position, text, source, by_person, topic)
select $1, $2, position, text, source, by_person, topic
from unnest($3::text[], $4::text[], $5::boolean[], $6::text[])
  with ordinality as given (text, source, by_person, topic, position);
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.int(arg_2))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_3))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_4))
  |> pog.parameter(pog.array(fn(value) { pog.bool(value) }, arg_5))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_6))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `add_version` query
/// defined in `./src/wiki/store/sql/add_version.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type AddVersionRow {
  AddVersionRow(number: Int)
}

/// Runs the `add_version` query
/// defined in `./src/wiki/store/sql/add_version.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn add_version(
  db: pog.Connection,
  id: String,
  arg_2: String,
  arg_3: String,
) -> Result(pog.Returned(AddVersionRow), pog.QueryError) {
  let decoder = {
    use number <- decode.field(0, decode.int)
    decode.success(AddVersionRow(number:))
  }

  "with page as (
  update wiki.page
  set version = version + 1, title = $3, deleted = false,
    confirmed_at = clock_timestamp()
  where id = $1
  returning id, version
)
insert into wiki.version (page_id, number, author, title)
select id, version, $2, $3 from page
returning number;
"
  |> pog.query
  |> pog.parameter(pog.text(id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `claim_page` query
/// defined in `./src/wiki/store/sql/claim_page.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ClaimPageRow {
  ClaimPageRow(id: String, title: String, version: Int, deleted: Bool)
}

/// A first writer can lose on either the page id or the subject key.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn claim_page(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  arg_3: String,
  arg_4: String,
  arg_5: String,
  arg_6: String,
) -> Result(pog.Returned(ClaimPageRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    use title <- decode.field(1, decode.string)
    use version <- decode.field(2, decode.int)
    use deleted <- decode.field(3, decode.bool)
    decode.success(ClaimPageRow(id:, title:, version:, deleted:))
  }

  "-- A first writer can lose on either the page id or the subject key.
insert into wiki.page (id, scope, kind, agent, subject_digest, title, version, deleted)
values ($1, $2, $3, $4, $5, $6, 0, false)
on conflict do nothing
returning id, title, version, deleted;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.parameter(pog.text(arg_5))
  |> pog.parameter(pog.text(arg_6))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `confirm` query
/// defined in `./src/wiki/store/sql/confirm.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn confirm(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "update wiki.page set confirmed_at = clock_timestamp() where id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `current` query
/// defined in `./src/wiki/store/sql/current.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type CurrentRow {
  CurrentRow(text: String, source: String, by_person: Bool, topic: String)
}

/// Runs the `current` query
/// defined in `./src/wiki/store/sql/current.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn current(
  db: pog.Connection,
  p_id: String,
) -> Result(pog.Returned(CurrentRow), pog.QueryError) {
  let decoder = {
    use text <- decode.field(0, decode.string)
    use source <- decode.field(1, decode.string)
    use by_person <- decode.field(2, decode.bool)
    use topic <- decode.field(3, decode.string)
    decode.success(CurrentRow(text:, source:, by_person:, topic:))
  }

  "select s.text, s.source, s.by_person, s.topic
from wiki.statement s
join wiki.page p on p.id = s.page_id and p.version = s.number
where p.id = $1
order by s.position;
"
  |> pog.query
  |> pog.parameter(pog.text(p_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Withdrawals still apply if a person makes the page again.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn drop_content(
  db: pog.Connection,
  page_id: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Withdrawals still apply if a person makes the page again.
with versions as (
  delete from wiki.version where page_id = $1
)
update wiki.page set deleted = true, title = '' where id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(page_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `enabled` query
/// defined in `./src/wiki/store/sql/enabled.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type EnabledRow {
  EnabledRow(scope: String)
}

/// Runs the `enabled` query
/// defined in `./src/wiki/store/sql/enabled.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn enabled(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(EnabledRow), pog.QueryError) {
  let decoder = {
    use scope <- decode.field(0, decode.string)
    decode.success(EnabledRow(scope:))
  }

  "select scope from wiki.switch where enabled and scope = any($1::text[]);
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `find_page` query
/// defined in `./src/wiki/store/sql/find_page.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindPageRow {
  FindPageRow(
    id: String,
    scope: String,
    kind: String,
    agent: String,
    title: String,
    version: Int,
    confirmed_at: Timestamp,
  )
}

/// Runs the `find_page` query
/// defined in `./src/wiki/store/sql/find_page.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_page(
  db: pog.Connection,
  p_id: String,
  arg_2: List(String),
  arg_3: String,
  arg_4: Bool,
) -> Result(pog.Returned(FindPageRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    use scope <- decode.field(1, decode.string)
    use kind <- decode.field(2, decode.string)
    use agent <- decode.field(3, decode.string)
    use title <- decode.field(4, decode.string)
    use version <- decode.field(5, decode.int)
    use confirmed_at <- decode.field(6, pog.timestamp_decoder())
    decode.success(FindPageRow(
      id:,
      scope:,
      kind:,
      agent:,
      title:,
      version:,
      confirmed_at:,
    ))
  }

  "select p.id, p.scope, p.kind, p.agent, p.title, p.version,
  p.confirmed_at at time zone 'utc' as confirmed_at
from wiki.page p
where p.id = $1 and not p.deleted and p.title <> ''
  and p.scope = any($2::text[])
  and ($4::boolean or p.agent in ('', $3));
"
  |> pog.query
  |> pog.parameter(pog.text(p_id))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.bool(arg_4))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `list_pages` query
/// defined in `./src/wiki/store/sql/list_pages.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ListPagesRow {
  ListPagesRow(
    id: String,
    scope: String,
    kind: String,
    agent: String,
    title: String,
    version: Int,
    confirmed_at: Timestamp,
  )
}

/// Pages of these scopes whose title or current statements hold every word.
/// `$2` is the agent whose section counts, `$3` whether every section does.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn list_pages(
  db: pog.Connection,
  arg_1: List(String),
  arg_2: String,
  arg_3: Bool,
  arg_4: List(String),
  arg_5: Int,
) -> Result(pog.Returned(ListPagesRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    use scope <- decode.field(1, decode.string)
    use kind <- decode.field(2, decode.string)
    use agent <- decode.field(3, decode.string)
    use title <- decode.field(4, decode.string)
    use version <- decode.field(5, decode.int)
    use confirmed_at <- decode.field(6, pog.timestamp_decoder())
    decode.success(ListPagesRow(
      id:,
      scope:,
      kind:,
      agent:,
      title:,
      version:,
      confirmed_at:,
    ))
  }

  "-- Pages of these scopes whose title or current statements hold every word.
-- `$2` is the agent whose section counts, `$3` whether every section does.
select p.id, p.scope, p.kind, p.agent, p.title, p.version,
  p.confirmed_at at time zone 'utc' as confirmed_at
from wiki.page p
where not p.deleted and p.title <> ''
  and p.scope = any($1::text[])
  and ($3::boolean or p.agent in ('', $2))
  and not exists (
    select 1 from unnest($4::text[]) as word
    where position(lower(word) in lower(p.title || ' ' || coalesce((
      select string_agg(s.text, ' ') from wiki.statement s
      where s.page_id = p.id and s.number = p.version), ''))) = 0
  )
order by lower(p.title), p.id
limit $5;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.bool(arg_3))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_4))
  |> pog.parameter(pog.int(arg_5))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `lock_page` query
/// defined in `./src/wiki/store/sql/lock_page.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LockPageRow {
  LockPageRow(
    id: String,
    scope: String,
    kind: String,
    agent: String,
    title: String,
    version: Int,
    deleted: Bool,
  )
}

/// Runs the `lock_page` query
/// defined in `./src/wiki/store/sql/lock_page.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_page(
  db: pog.Connection,
  id: String,
) -> Result(pog.Returned(LockPageRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    use scope <- decode.field(1, decode.string)
    use kind <- decode.field(2, decode.string)
    use agent <- decode.field(3, decode.string)
    use title <- decode.field(4, decode.string)
    use version <- decode.field(5, decode.int)
    use deleted <- decode.field(6, decode.bool)
    decode.success(LockPageRow(
      id:,
      scope:,
      kind:,
      agent:,
      title:,
      version:,
      deleted:,
    ))
  }

  "select id, scope, kind, agent, title, version, deleted
from wiki.page
where id = $1 and title <> ''
for update;
"
  |> pog.query
  |> pog.parameter(pog.text(id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `lock_subject` query
/// defined in `./src/wiki/store/sql/lock_subject.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LockSubjectRow {
  LockSubjectRow(id: String, title: String, version: Int, deleted: Bool)
}

/// A concurrent insert may have committed after claim_page took its snapshot.
/// Lock by subject, never by the shorter page id alone.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_subject(
  db: pog.Connection,
  scope: String,
  kind: String,
  agent: String,
  subject_digest: String,
) -> Result(pog.Returned(LockSubjectRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    use title <- decode.field(1, decode.string)
    use version <- decode.field(2, decode.int)
    use deleted <- decode.field(3, decode.bool)
    decode.success(LockSubjectRow(id:, title:, version:, deleted:))
  }

  "-- A concurrent insert may have committed after claim_page took its snapshot.
-- Lock by subject, never by the shorter page id alone.
select id, title, version, deleted
from wiki.page
where scope = $1 and kind = $2 and agent = $3 and subject_digest = $4
for update;
"
  |> pog.query
  |> pog.parameter(pog.text(scope))
  |> pog.parameter(pog.text(kind))
  |> pog.parameter(pog.text(agent))
  |> pog.parameter(pog.text(subject_digest))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `statements` query
/// defined in `./src/wiki/store/sql/statements.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type StatementsRow {
  StatementsRow(
    number: Int,
    text: String,
    source: String,
    by_person: Bool,
    topic: String,
  )
}

/// Runs the `statements` query
/// defined in `./src/wiki/store/sql/statements.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn statements(
  db: pog.Connection,
  page_id: String,
) -> Result(pog.Returned(StatementsRow), pog.QueryError) {
  let decoder = {
    use number <- decode.field(0, decode.int)
    use text <- decode.field(1, decode.string)
    use source <- decode.field(2, decode.string)
    use by_person <- decode.field(3, decode.bool)
    use topic <- decode.field(4, decode.string)
    decode.success(StatementsRow(number:, text:, source:, by_person:, topic:))
  }

  "select number, text, source, by_person, topic
from wiki.statement
where page_id = $1
order by number desc, position;
"
  |> pog.query
  |> pog.parameter(pog.text(page_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `switch` query
/// defined in `./src/wiki/store/sql/switch.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn switch(
  db: pog.Connection,
  arg_1: String,
  arg_2: Bool,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "insert into wiki.switch (scope, enabled)
values ($1, $2)
on conflict (scope) do update set enabled = excluded.enabled;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.bool(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `versions` query
/// defined in `./src/wiki/store/sql/versions.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type VersionsRow {
  VersionsRow(number: Int, author: String, title: String, written_at: Timestamp)
}

/// Runs the `versions` query
/// defined in `./src/wiki/store/sql/versions.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn versions(
  db: pog.Connection,
  page_id: String,
) -> Result(pog.Returned(VersionsRow), pog.QueryError) {
  let decoder = {
    use number <- decode.field(0, decode.int)
    use author <- decode.field(1, decode.string)
    use title <- decode.field(2, decode.string)
    use written_at <- decode.field(3, pog.timestamp_decoder())
    decode.success(VersionsRow(number:, author:, title:, written_at:))
  }

  "select number, author, title, written_at at time zone 'utc' as written_at
from wiki.version
where page_id = $1
order by number desc;
"
  |> pog.query
  |> pog.parameter(pog.text(page_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `withdraw` query
/// defined in `./src/wiki/store/sql/withdraw.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn withdraw(
  db: pog.Connection,
  arg_1: String,
  arg_2: List(String),
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "insert into wiki.withdrawn (page_id, source)
select $1, source from unnest($2::text[]) as source
on conflict do nothing;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `withdrawn` query
/// defined in `./src/wiki/store/sql/withdrawn.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type WithdrawnRow {
  WithdrawnRow(source: String)
}

/// Runs the `withdrawn` query
/// defined in `./src/wiki/store/sql/withdrawn.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn withdrawn(
  db: pog.Connection,
  page_id: String,
  arg_2: String,
) -> Result(pog.Returned(WithdrawnRow), pog.QueryError) {
  let decoder = {
    use source <- decode.field(0, decode.string)
    decode.success(WithdrawnRow(source:))
  }

  "select source from wiki.withdrawn
where page_id = $1 and ($2::text = '' or source = $2);
"
  |> pog.query
  |> pog.parameter(pog.text(page_id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
