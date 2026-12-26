//// This module contains the code to run the sql queries defined in
//// `./src/sessions/read_session/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/option.{type Option}
import pog

/// A row you get from running the `list_entries` query
/// defined in `./src/sessions/read_session/sql/list_entries.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ListEntriesRow {
  ListEntriesRow(
    sequence: Int,
    text: String,
    delivery: String,
    offered: Bool,
    recorded: Bool,
    turn_id: Option(String),
    state: Option(String),
    stop_requested: Bool,
    claim_key: Option(String),
    waiting: Bool,
    failure_code: Option(String),
    answer: Option(String),
    private_draft: Option(String),
  )
}

/// The messages of a session with their turns and answers, in message order.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn list_entries(
  db: pog.Connection,
  m_session_id: String,
) -> Result(pog.Returned(ListEntriesRow), pog.QueryError) {
  let decoder = {
    use sequence <- decode.field(0, decode.int)
    use text <- decode.field(1, decode.string)
    use delivery <- decode.field(2, decode.string)
    use offered <- decode.field(3, decode.bool)
    use recorded <- decode.field(4, decode.bool)
    use turn_id <- decode.field(5, decode.optional(decode.string))
    use state <- decode.field(6, decode.optional(decode.string))
    use stop_requested <- decode.field(7, decode.bool)
    use claim_key <- decode.field(8, decode.optional(decode.string))
    use waiting <- decode.field(9, decode.bool)
    use failure_code <- decode.field(10, decode.optional(decode.string))
    use answer <- decode.field(11, decode.optional(decode.string))
    use private_draft <- decode.field(12, decode.optional(decode.string))
    decode.success(ListEntriesRow(
      sequence:,
      text:,
      delivery:,
      offered:,
      recorded:,
      turn_id:,
      state:,
      stop_requested:,
      claim_key:,
      waiting:,
      failure_code:,
      answer:,
      private_draft:,
    ))
  }

  "-- The messages of a session with their turns and answers, in message order.
select
  m.sequence,
  m.body as text,
  m.delivery,
  m.offered,
  m.journal_key is not null as recorded,
  t.turn_id,
  t.state,
  t.stop_requested_at is not null as stop_requested,
  t.claim_key,
  coalesce(t.waiting_until > clock_timestamp(), false) as waiting,
  t.failure_code,
  a.body as answer,
  a.private_draft
from sessions.message m
left join sessions.turn t
  on t.session_id = m.session_id and t.message_sequence = m.sequence
left join sessions.answer a on a.turn_id = t.turn_id
where m.session_id = $1
order by coalesce(m.position, m.sequence);
"
  |> pog.query
  |> pog.parameter(pog.text(m_session_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
