//// This module contains the code to run the sql queries defined in
//// `./src/sessions/queue/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// Runs the `cancel` query
/// defined in `./src/sessions/queue/sql/cancel.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn cancel(
  db: pog.Connection,
  session_id: String,
  arg_2: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "update sessions.message set delivery = 'cancelled', target_turn_id = null
where session_id = $1 and sequence = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(session_id))
  |> pog.parameter(pog.int(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Match each sequence in the requested order to the corresponding old slot.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn reorder(
  db: pog.Connection,
  m_session_id: String,
  arg_2: List(Int),
  arg_3: List(Int),
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Match each sequence in the requested order to the corresponding old slot.
update sessions.message m set position = moved.slot
from unnest($2::bigint[], $3::bigint[]) as moved(sequence, slot)
where m.session_id = $1 and m.sequence = moved.sequence
  and coalesce(m.position, m.sequence) <> moved.slot;
"
  |> pog.query
  |> pog.parameter(pog.text(m_session_id))
  |> pog.parameter(pog.array(fn(value) { pog.int(value) }, arg_2))
  |> pog.parameter(pog.array(fn(value) { pog.int(value) }, arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `selected` query
/// defined in `./src/sessions/queue/sql/selected.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type SelectedRow {
  SelectedRow(
    delivery: String,
    slot: Int,
    started: Bool,
    recorded: Bool,
    offered: Bool,
  )
}

/// Just the slots being moved, in the order they are to be filled.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn selected(
  db: pog.Connection,
  m_session_id: String,
  arg_2: List(Int),
) -> Result(pog.Returned(SelectedRow), pog.QueryError) {
  let decoder = {
    use delivery <- decode.field(0, decode.string)
    use slot <- decode.field(1, decode.int)
    use started <- decode.field(2, decode.bool)
    use recorded <- decode.field(3, decode.bool)
    use offered <- decode.field(4, decode.bool)
    decode.success(SelectedRow(delivery:, slot:, started:, recorded:, offered:))
  }

  "-- Just the slots being moved, in the order they are to be filled.
select m.delivery, coalesce(m.position, m.sequence) as slot,
       t.turn_id is not null as started, m.journal_key is not null as recorded, m.offered
from sessions.message m
left join sessions.turn t on t.session_id = m.session_id and t.message_sequence = m.sequence
where m.session_id = $1 and m.sequence = any($2::bigint[])
order by slot;
"
  |> pog.query
  |> pog.parameter(pog.text(m_session_id))
  |> pog.parameter(pog.array(fn(value) { pog.int(value) }, arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
