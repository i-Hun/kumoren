//// This module contains the code to run the sql queries defined in
//// `./src/sessions/activity/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/option.{type Option}
import pog

/// A row you get from running the `interactive` query
/// defined in `./src/sessions/activity/sql/interactive.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type InteractiveRow {
  InteractiveRow(interactive: Bool)
}

/// Require an opening and check every correction, including unread ones.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn interactive(
  db: pog.Connection,
  t_urn_id: String,
) -> Result(pog.Returned(InteractiveRow), pog.QueryError) {
  let decoder = {
    use interactive <- decode.field(0, decode.bool)
    decode.success(InteractiveRow(interactive:))
  }

  "-- Require an opening and check every correction, including unread ones.
select exists (
  select 1 from sessions.turn t
  join sessions.message m on m.session_id = t.session_id and m.sequence = t.message_sequence
  where t.turn_id = $1 and not m.automated
    and not exists (
      select 1 from sessions.message c where c.target_turn_id = t.turn_id and c.automated
    )
) as interactive;
"
  |> pog.query
  |> pog.parameter(pog.text(t_urn_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Writes only when the mark differs.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn mark_seen(
  db: pog.Connection,
  session_id: String,
  seen_mark: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Writes only when the mark differs.
update sessions.session
set seen_mark = $2
where session_id = $1 and seen_mark is distinct from $2;
"
  |> pog.query
  |> pog.parameter(pog.text(session_id))
  |> pog.parameter(pog.text(seen_mark))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `read_activity` query
/// defined in `./src/sessions/activity/sql/read_activity.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ReadActivityRow {
  ReadActivityRow(
    session_id: String,
    seen_mark: Option(String),
    turn_id: String,
    state: String,
    stop_requested: Bool,
    waiting: Bool,
  )
}

/// Every turn of these sessions in the order of its message, with the mark of
/// what the person has seen. A session without a turn has no row.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn read_activity(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(ReadActivityRow), pog.QueryError) {
  let decoder = {
    use session_id <- decode.field(0, decode.string)
    use seen_mark <- decode.field(1, decode.optional(decode.string))
    use turn_id <- decode.field(2, decode.string)
    use state <- decode.field(3, decode.string)
    use stop_requested <- decode.field(4, decode.bool)
    use waiting <- decode.field(5, decode.bool)
    decode.success(ReadActivityRow(
      session_id:,
      seen_mark:,
      turn_id:,
      state:,
      stop_requested:,
      waiting:,
    ))
  }

  "-- Every turn of these sessions in the order of its message, with the mark of
-- what the person has seen. A session without a turn has no row.
select
  s.session_id,
  s.seen_mark,
  t.turn_id,
  t.state,
  t.stop_requested_at is not null as stop_requested,
  coalesce(t.waiting_until > clock_timestamp(), false) as waiting
from sessions.session s
join sessions.turn t on t.session_id = s.session_id
where s.session_id = any($1::text[])
order by s.session_id, t.message_sequence;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
