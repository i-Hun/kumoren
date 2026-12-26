//// This module contains the code to run the sql queries defined in
//// `./src/sessions/search_turns/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `find_turns` query
/// defined in `./src/sessions/search_turns/sql/find_turns.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindTurnsRow {
  FindTurnsRow(
    session_id: String,
    turn_id: String,
    question: Bool,
    snippet: String,
  )
}

/// One excerpt per finished turn. Prefer the question when both match.
/// Personal answers wrap the visible text in JSON; imports can be plain text.
/// strpos treats even %, _ and backslash literally.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_turns(
  db: pog.Connection,
  arg_1: List(String),
  arg_2: String,
) -> Result(pog.Returned(FindTurnsRow), pog.QueryError) {
  let decoder = {
    use session_id <- decode.field(0, decode.string)
    use turn_id <- decode.field(1, decode.string)
    use question <- decode.field(2, decode.bool)
    use snippet <- decode.field(3, decode.string)
    decode.success(FindTurnsRow(session_id:, turn_id:, question:, snippet:))
  }

  "-- One excerpt per finished turn. Prefer the question when both match.
-- Personal answers wrap the visible text in JSON; imports can be plain text.
-- strpos treats even %, _ and backslash literally.
select t.session_id, t.turn_id, hit.question,
       substr(hit.body, greatest(1, hit.pos - 60), 320) as snippet
from sessions.turn t
join sessions.session s on s.session_id = t.session_id
join sessions.message m on m.session_id = t.session_id and m.sequence = t.message_sequence
left join sessions.answer a on a.turn_id = t.turn_id and t.state = 'done'
cross join lateral (
  select part.question, part.body, strpos(lower(part.body), lower($2::text)) as pos
  from (values
    (true, m.body),
    (false, case
      when not pg_input_is_valid(a.body, 'jsonb') then a.body
      when jsonb_typeof(a.body::jsonb -> 'text') is distinct from 'string' then a.body
      when a.body::jsonb - 'text' = '{}'::jsonb then a.body::jsonb ->> 'text'
      else a.body end)
  ) part(question, body)
  where strpos(lower(part.body), lower($2::text)) > 0
  order by part.question desc
  limit 1
) hit
where t.session_id = any($1::text[]) and t.finished_at is not null
  and s.last_sequence > s.removed_through
  and not m.automated
order by m.created_at desc, t.session_id desc, m.sequence desc
limit 20;
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
