//// This module contains the code to run the sql queries defined in
//// `./src/sessions/turn_sessions/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `message_of_turn` query
/// defined in `./src/sessions/turn_sessions/sql/message_of_turn.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type MessageOfTurnRow {
  MessageOfTurnRow(request_key: String, body: String)
}

/// The request that opened the turn, independent of queue position.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn message_of_turn(
  db: pog.Connection,
  t_session_id: String,
  arg_2: String,
) -> Result(pog.Returned(MessageOfTurnRow), pog.QueryError) {
  let decoder = {
    use request_key <- decode.field(0, decode.string)
    use body <- decode.field(1, decode.string)
    decode.success(MessageOfTurnRow(request_key:, body:))
  }

  "-- The request that opened the turn, independent of queue position.
select m.request_key, m.body
from sessions.turn t
join sessions.message m
  on m.session_id = t.session_id and m.sequence = t.message_sequence
where t.session_id = $1 and t.turn_id = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(t_session_id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `sessions_of_turns` query
/// defined in `./src/sessions/turn_sessions/sql/sessions_of_turns.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type SessionsOfTurnsRow {
  SessionsOfTurnsRow(turn_id: String, session_id: String)
}

/// The session of each of these turns. A turn that is not one of a session is
/// not in the answer.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn sessions_of_turns(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(SessionsOfTurnsRow), pog.QueryError) {
  let decoder = {
    use turn_id <- decode.field(0, decode.string)
    use session_id <- decode.field(1, decode.string)
    decode.success(SessionsOfTurnsRow(turn_id:, session_id:))
  }

  "-- The session of each of these turns. A turn that is not one of a session is
-- not in the answer.
select turn_id, session_id
from sessions.turn
where turn_id = any($1::text[]);
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
