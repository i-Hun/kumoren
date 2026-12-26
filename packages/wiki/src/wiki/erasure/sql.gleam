//// This module contains the code to run the sql queries defined in
//// `./src/wiki/erasure/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// Runs the `drop_empty` query
/// defined in `./src/wiki/erasure/sql/drop_empty.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn drop_empty(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "delete from wiki.page p
where p.id = any($1::text[])
  and not exists (select 1 from wiki.statement s where s.page_id = p.id)
  and not exists (
    select 1 from wiki.version v where v.page_id = p.id and v.author <> ''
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

/// Takes every statement of these sources out of every version. A page that no
/// person wrote and that has nothing left goes whole.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn erase_sources(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(EraseSourcesRow), pog.QueryError) {
  let decoder = {
    use page_id <- decode.field(0, decode.string)
    decode.success(EraseSourcesRow(page_id:))
  }

  "-- Takes every statement of these sources out of every version. A page that no
-- person wrote and that has nothing left goes whole.
with gone as (
  delete from wiki.statement where source = any($1::text[]) returning page_id
)
select distinct page_id from gone;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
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
