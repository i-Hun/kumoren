//// What a sandbox operation leaves in the action log: its kind, a digest of
//// its id and a fixed reason of a refusal. Of a refused connection the sandbox
//// and the host. Never a command.

import audit
import egress
import gleam/bit_array
import gleam/crypto
import gleam/dict
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import identity

/// The reason when the turn may use no sandbox, or its person may not work any
/// more.
pub const not_allowed = "sandbox_not_allowed"

/// The reason when the store did not admit the operation: the claim is lost, or
/// the sandbox is not the one of the turn.
pub const operation_refused = "operation_refused"

/// The entry of an operation that may begin.
pub fn admitted(
  turn_id: String,
  owner: String,
  action: String,
  operation_id: String,
) -> audit.Action {
  entry(
    "sandbox.admit",
    "turn/" <> turn_id,
    Some(owner),
    audit.Allowed,
    [#("turn_id", turn_id), #("operation", kind(action))],
    operation_id,
  )
}

/// `reason` is one of the fixed words of this file. `owner` is `None` when
/// nobody knows whose turn it is.
pub fn refused_admission(
  grant: identity.Grant,
  owner: Option(String),
  action: String,
  operation_id: String,
  reason: String,
) -> audit.Action {
  let facts = [
    #("turn_id", grant.turn_id),
    #("operation", kind(action)),
    #("reason", reason),
  ]
  entry(
    "sandbox.admit",
    "turn/" <> grant.turn_id,
    owner,
    audit.Denied,
    facts,
    operation_id,
  )
}

/// The launcher closed an admission that it did not hear about.
pub fn withdrawn(
  grant: identity.Grant,
  owner: Option(String),
  action: String,
  operation_id: String,
  closed: Bool,
) -> audit.Action {
  let #(outcome, reason) = case closed {
    True -> #(audit.Done, [])
    False -> #(audit.Denied, [#("reason", operation_refused)])
  }
  let facts = [
    #("turn_id", grant.turn_id),
    #("operation", kind(action)),
    ..reason
  ]
  let target = "turn/" <> grant.turn_id
  entry("sandbox.withdraw", target, owner, outcome, facts, operation_id)
}

/// A finish carries no turn, so it names nobody.
pub fn refused_finish(operation_id: String) -> audit.Action {
  entry(
    "sandbox.finish",
    "sandbox",
    None,
    audit.Denied,
    [#("reason", operation_refused)],
    operation_id,
  )
}

/// A connection that the proxy of a sandbox refused.
pub fn denied_host(sandbox: String, host: String) -> audit.Action {
  audit.Action(
    actor: audit.Engine,
    on_behalf_of: None,
    name: "sandbox.network",
    target: "sandbox/" <> sandbox,
    outcome: audit.Denied,
    facts: dict.from_list([#("host", host_fact(host))]),
  )
}

/// Equality rejects normalization, extra commas and multiple names.
pub fn exact_host(host: String) -> Bool {
  egress.names(host) == Ok([host])
}

/// The action log takes 128 characters. Keep only names and fixed gate codes.
pub fn host_fact(host: String) -> audit.Fact {
  case host {
    "head-timeout"
    | "head-too-large"
    | "too-many-connections"
    | "invalid-request"
    | "unknown" -> audit.Code(host)
    _ ->
      case string.code_unit_size(host) <= 128 && exact_host(host) {
        True -> audit.Code(host)
        False -> audit.Code("sha256:" <> digest(host))
      }
  }
}

/// The asked action is text of the caller unless it is one of these.
fn kind(action: String) -> String {
  case action {
    "command" | "start" | "stop" | "state" -> action
    _ -> "other"
  }
}

fn entry(
  name: String,
  target: String,
  owner: Option(String),
  outcome: audit.Outcome,
  codes: List(#(String, String)),
  operation_id: String,
) -> audit.Action {
  let facts =
    [#("operation_id_digest", "sha256:" <> digest(operation_id)), ..codes]
    |> list.map(fn(code) { #(code.0, audit.Code(code.1)) })
    |> dict.from_list
  audit.Action(
    actor: audit.Engine,
    on_behalf_of: owner,
    name:,
    target:,
    outcome:,
    facts:,
  )
}

fn digest(text: String) -> String {
  crypto.hash(crypto.Sha256, bit_array.from_string(text))
  |> bit_array.base16_encode
  |> string.lowercase
}
