//// This module contains the code to run the sql queries defined in
//// `./src/wiki/erasure/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A form opened before erasure must not be able to submit the erased words
/// as a new manual edit. Only a change to the current version fences the form.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn advance_heads(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A form opened before erasure must not be able to submit the erased words
-- as a new manual edit. Only a change to the current version fences the form.
with advanced as (
  update wiki.page set version = version + 1
  where id = any($1::text[]) and title <> ''
  returning id, version, title
), added as (
  insert into wiki.version (page_id, number, author, title)
  select id, version, '', title from advanced
  returning page_id, number
)
insert into wiki.statement (page_id, number, position, text, source, by_person, topic)
select a.page_id, a.number, s.position, s.text, s.source, s.by_person, s.topic
from added a
join wiki.statement s on s.page_id = a.page_id and s.number = a.number - 1;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Retain only the subject digest and version counter of a wholly erased page.
/// It may be filled again, but never with the number of a stale open form.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn drop_empty(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Retain only the subject digest and version counter of a wholly erased page.
-- It may be filled again, but never with the number of a stale open form.
with hidden as (
  update wiki.page p set title = ''
  where p.id = any($1::text[]) and not p.deleted
    and not exists (select 1 from wiki.statement s where s.page_id = p.id)
    and not exists (
      select 1 from wiki.version v where v.page_id = p.id and v.author <> ''
    )
  returning id
)
delete from wiki.version v
using wiki.page p
where p.id = any($1::text[]) and v.page_id = p.id and v.author = ''
  and (v.number < p.version or p.id in (select id from hidden))
  and not exists (
    select 1 from wiki.statement s where s.page_id = p.id and s.number = v.number
  );
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `erase_scope` query
/// defined in `./src/wiki/erasure/sql/erase_scope.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn erase_scope(
  db: pog.Connection,
  scope: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "with switched as (
  delete from wiki.switch where scope = $1
)
delete from wiki.page where scope = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(scope))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `erase_sources` query
/// defined in `./src/wiki/erasure/sql/erase_sources.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type EraseSourcesRow {
  EraseSourcesRow(page_id: String)
}

/// An edited statement in a personal wiki now has the person's own words.
/// Keep those words, but not the citation. An empty $3 erases the person too.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn erase_sources(
  db: pog.Connection,
  arg_1: List(String),
  arg_2: List(String),
  source: String,
) -> Result(pog.Returned(EraseSourcesRow), pog.QueryError) {
  let decoder = {
    use page_id <- decode.field(0, decode.string)
    decode.success(EraseSourcesRow(page_id:))
  }

  "-- An edited statement in a personal wiki now has the person's own words.
-- Keep those words, but not the citation. An empty $3 erases the person too.
with withdrawals as (
  delete from wiki.withdrawn
  where page_id = any($1::text[]) and source = any($2::text[])
), corrected as (
  update wiki.statement set source = $3
  where page_id = any($1::text[]) and source = any($2::text[])
    and by_person and $3::text <> ''
  returning page_id, number
), gone as (
  delete from wiki.statement
  where page_id = any($1::text[]) and source = any($2::text[])
    and (not by_person or $3 = '')
  returning page_id, number
), changed as (
  select page_id, number from corrected
  union all
  select page_id, number from gone
)
select distinct c.page_id
from changed c
join wiki.page p on p.id = c.page_id and p.version = c.number;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_2))
  |> pog.parameter(pog.text(source))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `forget_author` query
/// defined in `./src/wiki/erasure/sql/forget_author.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn forget_author(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "update wiki.version set author = 'erased' where author = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `lock_sources` query
/// defined in `./src/wiki/erasure/sql/lock_sources.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LockSourcesRow {
  LockSourcesRow(id: String)
}

/// Lock before taking the snapshot that removes evidence: a save that held
/// the page while we waited may have copied a quote into another version.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_sources(
  db: pog.Connection,
  arg_1: String,
  arg_2: List(String),
) -> Result(pog.Returned(LockSourcesRow), pog.QueryError) {
  let decoder = {
    use id <- decode.field(0, decode.string)
    decode.success(LockSourcesRow(id:))
  }

  "-- Lock before taking the snapshot that removes evidence: a save that held
-- the page while we waited may have copied a quote into another version.
select p.id
from wiki.page p
where ($1::text = '' or p.scope = $1)
  and (
    exists (select 1 from wiki.statement s
            where s.page_id = p.id and s.source = any($2::text[]))
    or exists (select 1 from wiki.withdrawn w
               where w.page_id = p.id and w.source = any($2::text[]))
  )
order by p.id
for update;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
