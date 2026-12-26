//// This module contains the code to run the sql queries defined in
//// `./src/egress/lists/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `append_host` query
/// defined in `./src/egress/lists/sql/append_host.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type AppendHostRow {
  AppendHostRow(hosts: List(String))
}

/// Concurrent additions see the current row. A missing list stays inherited.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn append_host(
  db: pog.Connection,
  scope: String,
  arg_2: String,
) -> Result(pog.Returned(AppendHostRow), pog.QueryError) {
  let decoder = {
    use hosts <- decode.field(0, decode.list(decode.string))
    decode.success(AppendHostRow(hosts:))
  }

  "-- Concurrent additions see the current row. A missing list stays inherited.
update egress.list
set hosts = case when $2::text = any(hosts) then hosts
                 else array_append(hosts, $2) end,
    changed_at = clock_timestamp()
where scope = $1
returning hosts;
"
  |> pog.query
  |> pog.parameter(pog.text(scope))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `drop_list` query
/// defined in `./src/egress/lists/sql/drop_list.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn drop_list(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "delete from egress.list where scope = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `find_list` query
/// defined in `./src/egress/lists/sql/find_list.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindListRow {
  FindListRow(hosts: List(String))
}

/// Runs the `find_list` query
/// defined in `./src/egress/lists/sql/find_list.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_list(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(FindListRow), pog.QueryError) {
  let decoder = {
    use hosts <- decode.field(0, decode.list(decode.string))
    decode.success(FindListRow(hosts:))
  }

  "select hosts from egress.list where scope = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `put_list` query
/// defined in `./src/egress/lists/sql/put_list.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn put_list(
  db: pog.Connection,
  arg_1: String,
  arg_2: List(String),
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "insert into egress.list (scope, hosts)
values ($1, $2)
on conflict (scope) do update
set hosts = excluded.hosts, changed_at = clock_timestamp();
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
