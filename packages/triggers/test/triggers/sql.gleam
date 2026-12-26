//// This module contains the code to run the sql queries defined in
//// `./test/triggers/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/option.{type Option}
import pog

/// Move the request outside the rolling limit without waiting a day.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn age_wake(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Move the request outside the rolling limit without waiting a day.
update triggers.wake
set created_at = created_at - interval '25 hours'
where id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `wake_delivery` query
/// defined in `./test/triggers/sql/wake_delivery.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type WakeDeliveryRow {
  WakeDeliveryRow(message: Option(String), outcome: Option(String))
}

/// What remains on disk after the hub finishes a delivery.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn wake_delivery(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(WakeDeliveryRow), pog.QueryError) {
  let decoder = {
    use message <- decode.field(0, decode.optional(decode.string))
    use outcome <- decode.field(1, decode.optional(decode.string))
    decode.success(WakeDeliveryRow(message:, outcome:))
  }

  "-- What remains on disk after the hub finishes a delivery.
select message, outcome from triggers.wake where id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
