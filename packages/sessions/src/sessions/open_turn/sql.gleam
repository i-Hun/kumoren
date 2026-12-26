//// This module contains the code to run the sql queries defined in
//// `./src/sessions/open_turn/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/option.{type Option}
import pog

/// A row you get from running the `find_message` query
/// defined in `./src/sessions/open_turn/sql/find_message.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindMessageRow {
  FindMessageRow(target_turn_id: Option(String))
}

/// The message of the turn request, if it exists.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_message(
  db: pog.Connection,
  session_id: String,
  arg_2: Int,
) -> Result(pog.Returned(FindMessageRow), pog.QueryError) {
  let decoder = {
    use target_turn_id <- decode.field(0, decode.optional(decode.string))
    decode.success(FindMessageRow(target_turn_id:))
  }

  "-- The message of the turn request, if it exists.
select target_turn_id
from sessions.message
where session_id = $1 and sequence = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(session_id))
  |> pog.parameter(pog.int(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `find_turn` query
/// defined in `./src/sessions/open_turn/sql/find_turn.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindTurnRow {
  FindTurnRow(session_id: String, message_sequence: Int)
}

/// The turn with this id, if any.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_turn(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(FindTurnRow), pog.QueryError) {
  let decoder = {
    use session_id <- decode.field(0, decode.string)
    use message_sequence <- decode.field(1, decode.int)
    decode.success(FindTurnRow(session_id:, message_sequence:))
  }

  "-- The turn with this id, if any.
select session_id, message_sequence
from sessions.turn
where turn_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `find_turn_for_message` query
/// defined in `./src/sessions/open_turn/sql/find_turn_for_message.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindTurnForMessageRow {
  FindTurnForMessageRow(turn_id: String)
}

/// The turn of this message, if any.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_turn_for_message(
  db: pog.Connection,
  session_id: String,
  arg_2: Int,
) -> Result(pog.Returned(FindTurnForMessageRow), pog.QueryError) {
  let decoder = {
    use turn_id <- decode.field(0, decode.string)
    decode.success(FindTurnForMessageRow(turn_id:))
  }

  "-- The turn of this message, if any.
select turn_id
from sessions.turn
where session_id = $1 and message_sequence = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(session_id))
  |> pog.parameter(pog.int(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
