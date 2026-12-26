//// This module contains the code to run the sql queries defined in
//// `./src/approvals/rules/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `asked` query
/// defined in `./src/approvals/rules/sql/asked.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type AskedRow {
  AskedRow(approvers: List(String))
}

/// Runs the `asked` query
/// defined in `./src/approvals/rules/sql/asked.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn asked(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(AskedRow), pog.QueryError) {
  let decoder = {
    use approvers <- decode.field(0, decode.list(decode.string))
    decode.success(AskedRow(approvers:))
  }

  "select approvers
from approvals.request
where request_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `delete_rule` query
/// defined in `./src/approvals/rules/sql/delete_rule.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn delete_rule(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "delete from approvals.rule
where tool = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `list_rules` query
/// defined in `./src/approvals/rules/sql/list_rules.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ListRulesRow {
  ListRulesRow(tool: String, approvers: List(String))
}

/// Runs the `list_rules` query
/// defined in `./src/approvals/rules/sql/list_rules.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn list_rules(
  db: pog.Connection,
) -> Result(pog.Returned(ListRulesRow), pog.QueryError) {
  let decoder = {
    use tool <- decode.field(0, decode.string)
    use approvers <- decode.field(1, decode.list(decode.string))
    decode.success(ListRulesRow(tool:, approvers:))
  }

  "select tool, approvers
from approvals.rule
order by tool;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `put_rule` query
/// defined in `./src/approvals/rules/sql/put_rule.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn put_rule(
  db: pog.Connection,
  arg_1: String,
  arg_2: List(String),
  arg_3: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "insert into approvals.rule (tool, approvers, changed_by)
values ($1, $2, $3)
on conflict (tool) do update
set approvers = excluded.approvers,
  changed_by = excluded.changed_by,
  changed_at = clock_timestamp();
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.array(fn(value) { pog.text(value) }, arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `waiting_for` query
/// defined in `./src/approvals/rules/sql/waiting_for.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type WaitingForRow {
  WaitingForRow(
    request_id: String,
    turn_id: String,
    tool: String,
    arguments: String,
    action_digest: String,
    expires_at: String,
  )
}

/// The open questions that this person may answer, the oldest first.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn waiting_for(
  db: pog.Connection,
  any: String,
) -> Result(pog.Returned(WaitingForRow), pog.QueryError) {
  let decoder = {
    use request_id <- decode.field(0, decode.string)
    use turn_id <- decode.field(1, decode.string)
    use tool <- decode.field(2, decode.string)
    use arguments <- decode.field(3, decode.string)
    use action_digest <- decode.field(4, decode.string)
    use expires_at <- decode.field(5, decode.string)
    decode.success(WaitingForRow(
      request_id:,
      turn_id:,
      tool:,
      arguments:,
      action_digest:,
      expires_at:,
    ))
  }

  "-- The open questions that this person may answer, the oldest first.
select
  request_id,
  turn_id,
  tool,
  arguments,
  action_digest,
  to_char(expires_at at time zone 'utc', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"')
    as expires_at
from approvals.request
where $1 = any (approvers) and state = 'open' and expires_at > clock_timestamp()
order by created_at
limit 200;
"
  |> pog.query
  |> pog.parameter(pog.text(any))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
