//// This module contains the code to run the sql queries defined in
//// `./src/webhooks/add_notice/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `add_card_notice` query
/// defined in `./src/webhooks/add_notice/sql/add_card_notice.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type AddCardNoticeRow {
  AddCardNoticeRow(number: Int)
}

/// The next notice of a key, about a card of a board. The number is taken as for
/// a turn, in `add_notice.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn add_card_notice(
  db: pog.Connection,
  key_id: String,
  arg_2: String,
  arg_3: String,
  arg_4: Int,
  arg_5: String,
) -> Result(pog.Returned(AddCardNoticeRow), pog.QueryError) {
  let decoder = {
    use number <- decode.field(0, decode.int)
    decode.success(AddCardNoticeRow(number:))
  }

  "-- The next notice of a key, about a card of a board. The number is taken as for
-- a turn, in `add_notice.sql`.
with counted as (
  update webhooks.address
  set last_number = last_number + 1
  where key_id = $1 and url is not null
  returning key_id, last_number
)
insert into webhooks.notice (key_id, number, team, task_id, revision, state)
select key_id, last_number, $2, $3, $4, $5
from counted
returning number;
"
  |> pog.query
  |> pog.parameter(pog.text(key_id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.int(arg_4))
  |> pog.parameter(pog.text(arg_5))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `add_notice` query
/// defined in `./src/webhooks/add_notice/sql/add_notice.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type AddNoticeRow {
  AddNoticeRow(number: Int)
}

/// The next notice of an address, if it wants to hear. The lock of the address
/// lasts until the end of the transaction, so a higher number is never visible
/// before a lower one. An empty team stands for none.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn add_notice(
  db: pog.Connection,
  key_id: String,
  arg_2: String,
  arg_3: String,
  arg_4: String,
  arg_5: String,
) -> Result(pog.Returned(AddNoticeRow), pog.QueryError) {
  let decoder = {
    use number <- decode.field(0, decode.int)
    decode.success(AddNoticeRow(number:))
  }

  "-- The next notice of an address, if it wants to hear. The lock of the address
-- lasts until the end of the transaction, so a higher number is never visible
-- before a lower one. An empty team stands for none.
with counted as (
  update webhooks.address
  set last_number = last_number + 1
  where key_id = $1 and url is not null
  returning key_id, last_number
)
insert into webhooks.notice (key_id, number, turn_id, conversation, state, team)
select key_id, last_number, $2, $3, $4, nullif($5, '')
from counted
returning number;
"
  |> pog.query
  |> pog.parameter(pog.text(key_id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.parameter(pog.text(arg_5))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
