//// Public entry for the approval rules of tools (ADR-0113): who may allow a call
//// of a tool, and the open questions that one person may answer. `approvals` is
//// the entry for one question.

import approvals/rules/postgres
import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import pog
import storage

/// The people who may allow a call of `tool`: `server/tool`, every tool of a
/// server as `server/*`, or `send`.
pub type Rule {
  Rule(tool: String, approvers: List(String))
}

/// Why a rule was not written.
pub type Refusal {
  /// The field is named.
  Invalid(field: String)
  Failed(storage.Failure)
}

/// One open question with what its approver has to see.
pub type Waiting {
  Waiting(
    request_id: String,
    turn_id: String,
    tool: String,
    arguments: String,
    action_digest: String,
    /// RFC 3339 in UTC.
    expires_at: String,
  )
}

/// The most approvers of one rule.
pub const approvers_limit = 50

const id_characters =
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:"

/// Every rule, by tool.
pub fn list(db: pog.Connection) -> Result(List(Rule), storage.Failure) {
  use found <- result.map(postgres.list(db))
  list.map(found, fn(row) { Rule(tool: row.0, approvers: row.1) })
}

/// Writes the rule of a tool, over the one that was there.
pub fn put(
  db: pog.Connection,
  tool tool: String,
  approvers approvers: List(String),
  person person: String,
) -> Result(Nil, Refusal) {
  let approvers = approvers |> list.unique |> list.sort(string.compare)
  let count = list.length(approvers)
  use <- bool.guard(!is_tool(tool), Error(Invalid("tool")))
  use <- bool.guard(
    count == 0 || count > approvers_limit || !list.all(approvers, is_id),
    Error(Invalid("approvers")),
  )
  postgres.put(db, tool, approvers, person) |> result.map_error(Failed)
}

/// Whether there was a rule to remove.
pub fn remove(
  db: pog.Connection,
  tool: String,
) -> Result(Bool, storage.Failure) {
  postgres.delete(db, tool) |> result.map(fn(count) { count > 0 })
}

/// Who may allow a call of this tool, or nothing without a rule. The rule of the
/// tool itself counts before the one of its server.
pub fn approvers(rules: List(Rule), tool: String) -> Option(List(String)) {
  let named = fn(name) {
    list.find(rules, fn(rule) { rule.tool == name })
    |> result.map(fn(rule) { rule.approvers })
  }
  let found = case named(tool), string.split_once(tool, "/") {
    Ok(approvers), _ -> Ok(approvers)
    Error(Nil), Ok(#(server, _)) -> named(server <> "/*")
    Error(Nil), Error(Nil) -> Error(Nil)
  }
  case found {
    Ok(approvers) -> Some(approvers)
    Error(Nil) -> None
  }
}

/// The questions that this person may answer now, the oldest first.
pub fn waiting_for(
  db: pog.Connection,
  person: String,
) -> Result(List(Waiting), storage.Failure) {
  use found <- result.map(postgres.waiting_for(db, person))
  list.map(found, fn(row) {
    Waiting(
      request_id: row.request_id,
      turn_id: row.turn_id,
      tool: row.tool,
      arguments: row.arguments,
      action_digest: row.action_digest,
      expires_at: row.expires_at,
    )
  })
}

/// Who may answer the question with this id. Empty when there is none.
pub fn asked_of(
  db: pog.Connection,
  request_id: String,
) -> Result(List(String), storage.Failure) {
  postgres.asked(db, request_id)
}

fn is_tool(tool: String) -> Bool {
  case string.split(tool, "/") {
    ["send"] -> True
    [server, "*"] -> is_id(server)
    [server, name] -> is_id(server) && is_id(name)
    _ -> False
  }
}

/// 1..128 characters that the audit journal takes, without `/`.
fn is_id(value: String) -> Bool {
  let characters = string.to_graphemes(value)
  let length = list.length(characters)
  length > 0
  && length <= 128
  && list.all(characters, string.contains(id_characters, _))
}
