//// The approval rules of tools in the public API (ADR-0113): an administrator
//// names who may allow the calls of a tool. Nobody else sees them.

import approval_rules.{type Rule}
import audit
import gleam/bool
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/json.{type Json}
import gleam/list
import gleam/option.{None}
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/record
import hub/reply
import hub/team_roles
import people.{type Person}
import rights
import storage
import wisp.{type Request, type Response}

/// Why a request is not served.
type Stop {
  NotAdministrator(rights.Refusal)
  Invalid(field: String)
  /// Nobody can say now: the same request may be sent again.
  Unread
  Broken(detail: String)
}

/// Every rule, and the people who can be named.
pub fn index(
  _request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  let found = {
    use Nil <- result.try(administrator(context, person, "approval.rules_read"))
    use rules <- result.try(
      approval_rules.list(context.db) |> result.map_error(stored),
    )
    use #(names, active) <- result.map(everybody(context))
    reply.ok(
      [
        #("rules", json.array(rules, rule_json(_, names))),
        #("people", json.array(active, fn(id) { person_json(id, names) })),
      ],
      200,
    )
  }
  either(found)
}

/// Writes the rule of one tool. No approvers takes it away.
pub fn put(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  let wanted = {
    use tool <- decode.field("tool", decode.string)
    use approvers <- decode.field("approvers", decode.list(decode.string))
    decode.success(#(tool, approvers))
  }
  use body <- wisp.require_json(request)
  case decode.run(body, wanted) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(#(tool, approvers)) -> {
      let changed = {
        use Nil <- result.try(administrator(
          context,
          person,
          "approval.rule_changed",
        ))
        use #(_, active) <- result.try(everybody(context))
        use <- bool.guard(
          !list.all(approvers, list.contains(active, _)),
          Error(Invalid("approvers")),
        )
        write(context, person, tool, approvers)
        |> result.replace(wisp.response(204))
      }
      either(changed)
    }
  }
}

/// The rule and its entry in the action log are written together.
fn write(
  context: Context,
  person: Person,
  tool: String,
  approvers: List(String),
) -> Result(Nil, Stop) {
  use tx <- storage.transaction(context.db, stored)
  use Nil <- result.try(case approvers {
    [] ->
      approval_rules.remove(tx, tool)
      |> result.replace(Nil)
      |> result.map_error(stored)
    _ ->
      approval_rules.put(tx, tool:, approvers:, person: person.id)
      |> result.map_error(fn(refusal) {
        case refusal {
          approval_rules.Invalid(field:) -> Invalid(field)
          approval_rules.Failed(failure) -> stored(failure)
        }
      })
  })
  entry(person, "approval.rule_changed", target(tool), audit.Allowed)
  |> audit.record_action(tx, _)
  |> result.map_error(stored)
}

/// The action log takes no `*`.
fn target(tool: String) -> String {
  "approval-rule/" <> string.replace(tool, "*", "_all")
}

/// Only an administrator of the company goes on. A refusal is in the action log.
fn administrator(
  context: Context,
  person: Person,
  action: String,
) -> Result(Nil, Stop) {
  rights.require_administrator(rights.postgres(context.db), person: person.id)
  |> result.map_error(fn(refusal) {
    case refusal == rights.Denied {
      True ->
        record.keep(
          context,
          entry(person, action, "approval-rule", audit.Denied),
        )
      False -> Nil
    }
    NotAdministrator(refusal)
  })
}

fn entry(
  person: Person,
  action: String,
  target: String,
  outcome: audit.Outcome,
) -> audit.Action {
  record.action(audit.Person(person.id), None, action, target, outcome)
}

/// The name of everybody, and the ids of those who can sign in.
fn everybody(
  context: Context,
) -> Result(#(Dict(String, String), List(String)), Stop) {
  use found <- result.map(
    people.everybody(context.people) |> result.replace_error(Unread),
  )
  let names =
    list.map(found, fn(one) { #(one.person.id, team_roles.label(one.person)) })
    |> dict.from_list
  let active =
    list.filter(found, fn(one) { one.status == people.Active })
    |> list.map(fn(one) { one.person.id })
  #(names, active)
}

fn person_json(id: String, names: Dict(String, String)) -> Json {
  json.object([
    #("id", json.string(id)),
    #("name", json.string(dict.get(names, id) |> result.unwrap(id))),
  ])
}

fn rule_json(rule: Rule, names: Dict(String, String)) -> Json {
  json.object([
    #("tool", json.string(rule.tool)),
    #("approvers", json.array(rule.approvers, person_json(_, names))),
  ])
}

fn stored(failure: storage.Failure) -> Stop {
  case failure {
    storage.Unavailable -> Unread
    storage.Constraint(name:) -> Broken(name)
    storage.Defect(detail:) -> Broken(detail)
  }
}

fn either(answer: Result(Response, Stop)) -> Response {
  case answer {
    Ok(response) -> response
    Error(Invalid(field)) -> reply.problem("invalid_" <> field, 422)
    Error(Unread) -> reply.problem("try_again", 503)
    Error(Broken(detail)) -> reply.defect("approval rules: " <> detail)
    Error(NotAdministrator(refusal)) ->
      case refusal {
        rights.Denied -> reply.problem("forbidden", 403)
        rights.TryAgain -> reply.problem("try_again", 503)
        rights.Invalid(_)
        | rights.NotFound
        | rights.TeamExists
        | rights.RoleChanged
        | rights.LastAdministrator
        | rights.AdministratorExists
        | rights.Failed(_) ->
          reply.defect("approval rules: " <> string.inspect(refusal))
      }
  }
}
