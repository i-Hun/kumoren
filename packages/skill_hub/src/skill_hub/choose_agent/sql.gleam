//// This module contains the code to run the sql queries defined in
//// `./src/skill_hub/choose_agent/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/time/timestamp.{type Timestamp}
import pog

/// Runs the `clear_agent` query
/// defined in `./src/skill_hub/choose_agent/sql/clear_agent.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn clear_agent(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "delete from skill_hub.chosen_agent where conversation = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `find_agents` query
/// defined in `./src/skill_hub/choose_agent/sql/find_agents.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindAgentsRow {
  FindAgentsRow(
    conversation: String,
    scope: String,
    name: String,
    chosen_at: Timestamp,
  )
}

/// The agents of these conversations, and since when.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_agents(
  db: pog.Connection,
  arg_1: List(String),
) -> Result(pog.Returned(FindAgentsRow), pog.QueryError) {
  let decoder = {
    use conversation <- decode.field(0, decode.string)
    use scope <- decode.field(1, decode.string)
    use name <- decode.field(2, decode.string)
    use chosen_at <- decode.field(3, pog.timestamp_decoder())
    decode.success(FindAgentsRow(conversation:, scope:, name:, chosen_at:))
  }

  "-- The agents of these conversations, and since when.
select conversation, scope, name, chosen_at at time zone 'utc' as chosen_at
from skill_hub.chosen_agent
where conversation = any($1::text[]);
"
  |> pog.query
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A message may choose an agent but cannot change an existing choice.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn insert_agent(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  arg_3: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A message may choose an agent but cannot change an existing choice.
insert into skill_hub.chosen_agent (conversation, scope, name)
values ($1, $2, $3)
on conflict (conversation) do nothing;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// No turn is running under the session lock. An opening waiting for that
/// lock may have begun its transaction before this change. Use the epoch
/// so opened_before cannot skip the new agent even with a turn.opened
/// timestamp from transaction start. Every later turn gets this choice.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn replace_agent(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  arg_3: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- No turn is running under the session lock. An opening waiting for that
-- lock may have begun its transaction before this change. Use the epoch
-- so opened_before cannot skip the new agent even with a turn.opened
-- timestamp from transaction start. Every later turn gets this choice.
insert into skill_hub.chosen_agent (conversation, scope, name, chosen_at)
values ($1, $2, $3, to_timestamp(0))
on conflict (conversation) do update
set scope = excluded.scope, name = excluded.name, chosen_at = excluded.chosen_at;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
