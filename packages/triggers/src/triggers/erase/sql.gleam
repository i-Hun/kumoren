//// This module contains the code to run the sql queries defined in
//// `./src/triggers/erase/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// Everything that this person set to start, with its history.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn erase_of_person(
  db: pog.Connection,
  t_person_id: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Everything that this person set to start, with its history.
with runs as (
  delete from triggers.run r using triggers.trigger t
  where r.trigger_id = t.id and t.person_id = $1
), wakes as (
  delete from triggers.wake where person_id = $1
)
delete from triggers.trigger where person_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(t_person_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// These conversations' wakes, run messages and the events behind them.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn erase_run_texts(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- These conversations' wakes, run messages and the events behind them.
with wakes as (
  delete from triggers.wake where session_id = any($1::text[])
)
update triggers.run
set event = null, message = null
where session_id = any($1::text[]);
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
