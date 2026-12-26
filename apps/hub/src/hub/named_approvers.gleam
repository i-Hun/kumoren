//// Who may answer the question about a call (ADR-0113): the person of the
//// conversation, or the people whom a rule of an administrator names for the
//// tool. A rule only takes away: it never lets a call go unasked, and what
//// nobody may allow is refused.

import approval_rules.{type Rule}
import approvals
import gleam/dict
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/mcp/caller
import hub/team_roles
import people
import storage

/// Why no question was stored.
pub type Unasked {
  /// The rules of these tools name no person in common.
  NoCommonApprover
  Refused(approvals.Refusal)
}

/// The rules as they are now.
pub fn rules(context: Context) -> Result(List(Rule), approvals.Refusal) {
  approval_rules.list(context.db) |> result.map_error(refusal)
}

/// Whether a rule names who may allow this tool.
pub fn ruled(
  context: Context,
  tool: String,
) -> Result(Bool, approvals.Refusal) {
  use rules <- result.map(rules(context))
  option.is_some(approval_rules.approvers(rules, tool))
}

/// Stores the question for whoever may answer it. One that was asked before
/// stays with the people it was asked, also when a rule has changed since.
pub fn ask(
  context: Context,
  request_id request_id: String,
  turn_id turn_id: String,
  tool tool: String,
  arguments arguments: String,
  person person: String,
) -> Result(Nil, Unasked) {
  use found <- result.try(
    approvals.find_question(context.db, request_id)
    |> result.map_error(Refused),
  )
  case found {
    Some(question) if question.tool == tool && question.arguments == arguments ->
      Ok(Nil)
    // None, or another call with this id: `request` tells them apart.
    Some(_) | None -> {
      use rules <- result.try(rules(context) |> result.map_error(Refused))
      use approvers <- result.try(of(rules, tools(tool, arguments), person))
      approvals.request(
        approvals.postgres(context.db),
        mode: approvals.AlwaysAsk,
        request_id:,
        turn_id:,
        tool:,
        arguments:,
        approvers:,
        ttl_seconds: context.approval_seconds,
      )
      |> result.replace(Nil)
      |> result.map_error(Refused)
    }
  }
}

/// The people whom the rules of all these tools name, or the person of the
/// conversation when no tool has a rule.
fn of(
  rules: List(Rule),
  tools: List(String),
  person: String,
) -> Result(List(String), Unasked) {
  let named =
    list.filter_map(tools, fn(tool) {
      option.to_result(approval_rules.approvers(rules, tool), Nil)
    })
  case named {
    [] -> Ok([person])
    [first, ..others] -> {
      let common =
        list.filter(first, fn(one) { list.all(others, list.contains(_, one)) })
      case common {
        [] -> Error(NoCommonApprover)
        _ -> Ok(common)
      }
    }
  }
}

/// A tool of a list that other people allow than the first one, so that no one
/// question can cover both.
pub fn apart(rules: List(Rule), tools: List(String)) -> Option(String) {
  case tools {
    [] -> None
    [first, ..others] -> {
      let people = approval_rules.approvers(rules, first)
      list.find(others, fn(tool) {
        approval_rules.approvers(rules, tool) != people
      })
      |> option.from_result
    }
  }
}

/// The tools that a question is about.
pub fn tools(tool: String, arguments: String) -> List(String) {
  case tool == caller.call_tools {
    True -> listed(arguments)
    False -> [tool]
  }
}

/// The tools in the text of a list that the person sees.
pub fn listed(text: String) -> List(String) {
  string.split(text, "\n")
  |> list.filter_map(fn(line) {
    case string.split(line, " ") {
      ["", ..] -> Error(Nil)
      [_, tool] -> Ok(tool)
      _ -> Error(Nil)
    }
  })
  |> list.unique
}

/// What people are called, in the order of `ids`. An id that nobody has stays.
pub fn names(
  context: Context,
  ids: List(String),
) -> Result(List(String), people.Refusal) {
  use everybody <- result.map(people.everybody(context.people))
  let known =
    list.map(everybody, fn(one) {
      #(one.person.id, team_roles.label(one.person))
    })
    |> dict.from_list
  list.map(ids, fn(id) { dict.get(known, id) |> result.unwrap(id) })
}

/// A failure of the database as a refusal of `approvals`.
pub fn refusal(failure: storage.Failure) -> approvals.Refusal {
  case failure {
    storage.Unavailable -> approvals.TryAgain
    storage.Constraint(name:) -> approvals.Failed(name)
    storage.Defect(detail:) -> approvals.Failed(detail)
  }
}
