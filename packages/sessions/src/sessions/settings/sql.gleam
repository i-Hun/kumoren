//// This module contains the code to run the sql queries defined in
//// `./src/sessions/settings/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// Runs the `change_model` query
/// defined in `./src/sessions/settings/sql/change_model.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn change_model(
  db: pog.Connection,
  arg_1: String,
  model_name: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "update sessions.session set model_name = $2 where session_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(model_name))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `running_turn` query
/// defined in `./src/sessions/settings/sql/running_turn.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type RunningTurnRow {
  RunningTurnRow(running: Bool)
}

/// Like a read, a conversation without a message is unknown. A waiting
/// or stopping turn still has state 'running'.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn running_turn(
  db: pog.Connection,
  session_id: String,
) -> Result(pog.Returned(RunningTurnRow), pog.QueryError) {
  let decoder = {
    use running <- decode.field(0, decode.bool)
    decode.success(RunningTurnRow(running:))
  }

  "-- Like a read, a conversation without a message is unknown. A waiting
-- or stopping turn still has state 'running'.
select exists (
  select 1 from sessions.turn where session_id = $1 and state = 'running'
) as running
where exists (select 1 from sessions.message where session_id = $1);
"
  |> pog.query
  |> pog.parameter(pog.text(session_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
