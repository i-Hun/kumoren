//// The report of spend as a person reads it, and who may read which. Everybody
//// reads their own, a lead what counts for their team, an administrator all of
//// it (ADR-0105). Whose conversation is whose stays with its person.

import api_keys
import audit
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/order
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/record
import people.{type Person}
import rights
import sessions
import spend_report
import storage
import turn_sessions

/// Whose spend is asked for.
pub type Scope {
  Own
  Company
  /// By the name in the request, which is the text of the caller.
  Team(name: String)
}

/// What one row stands for.
pub type By {
  ByModel
  ByDay
  ByMonth
  ByConversation
  ByPerson
  ByTeam
}

/// `key` is empty for what has no name, `team` is set for a conversation with
/// the agent of a team.
pub type Row {
  Row(
    key: String,
    label: String,
    team: Option(String),
    requests: Int,
    settled_micro: Int,
    held_micro: Int,
    input_tokens: Int,
    output_tokens: Int,
  )
}

/// Why no report was given.
pub type Failure {
  /// Only for an administrator.
  Forbidden
  /// Not for this person, or there is no such team.
  UnknownTeam
  /// This report has no such rows.
  NotByThis
  Rights(rights.Refusal)
  People(people.Refusal)
  Database(storage.Failure)
  /// The entry about the reading was not written, so nothing is told.
  NotRecorded
}

/// What the person may see besides their own spend.
pub type Sees {
  Sees(company: Bool, teams: List(String))
}

const read_action = "spend.read"

pub fn sees(context: Context, person: Person) -> Result(Sees, rights.Refusal) {
  use managed <- result.map(rights.management(
    rights.postgres(context.db),
    person: person.id,
  ))
  Sees(company: managed.team_creation == rights.Permitted, teams: managed.teams)
}

/// Reading what is not only one's own is recorded, a refused reading too.
/// `since` is the first day in UTC that counts, `None` the whole history.
pub fn read(
  context: Context,
  person: Person,
  scope: Scope,
  by: By,
  since: Option(String),
) -> Result(List(Row), Failure) {
  use _ <- result.try(case offers(scope, by) {
    True -> Ok(Nil)
    False -> Error(NotByThis)
  })
  case scope {
    Own -> rows(context, person, Some("person/" <> person.id), by, since)
    Company | Team(_) -> of_others(context, person, scope, by, since)
  }
}

fn offers(scope: Scope, by: By) -> Bool {
  case by {
    ByModel | ByDay | ByMonth -> True
    // Whose conversation is whose is shown to its person alone.
    ByConversation -> scope == Own
    ByPerson -> scope != Own
    ByTeam -> scope == Company
  }
}

fn of_others(
  context: Context,
  person: Person,
  scope: Scope,
  by: By,
  since: Option(String),
) -> Result(List(Row), Failure) {
  use seen <- result.try(sees(context, person) |> result.map_error(Rights))
  let #(target, account, refusal) = case scope {
    Team(name) -> #(
      "team/" <> name,
      Some("team/" <> name),
      case list.contains(seen.teams, name) {
        True -> None
        False -> Some(UnknownTeam)
      },
    )
    Own | Company -> #("company", None, case seen.company {
      True -> None
      False -> Some(Forbidden)
    })
  }
  case refusal {
    Some(refusal) -> {
      // The name in the request is the text of the caller and is not kept.
      let target = case scope {
        Team(_) -> "team"
        Own | Company -> "company"
      }
      record.keep(context, entry(person, target, audit.Denied))
      Error(refusal)
    }
    None -> {
      use _ <- result.try(
        context.record(entry(person, target, audit.Allowed))
        |> result.replace_error(NotRecorded),
      )
      rows(context, person, account, by, since)
    }
  }
}

fn entry(
  person: Person,
  target: String,
  outcome: audit.Outcome,
) -> audit.Action {
  record.action(audit.Person(person.id), None, read_action, target, outcome)
}

fn rows(
  context: Context,
  person: Person,
  account: Option(String),
  by: By,
  since: Option(String),
) -> Result(List(Row), Failure) {
  let key = case by {
    ByModel -> spend_report.ByModel
    ByDay -> spend_report.ByDay
    ByMonth -> spend_report.ByMonth
    ByConversation -> spend_report.ByTurn
    ByPerson -> spend_report.ByPerson
    ByTeam -> spend_report.ByTeam
  }
  use found <- result.try(
    spend_report.read(
      context.db,
      period: context.period,
      since:,
      of: account,
      by: key,
    )
    |> result.map_error(Database),
  )
  case by {
    ByModel -> Ok(dearest_first(list.map(found, plain(_, fn(key) { key }))))
    ByDay | ByMonth ->
      Ok(
        list.map(found, plain(_, fn(key) { key }))
        |> list.sort(fn(a, b) { string.compare(b.key, a.key) }),
      )
    ByTeam -> Ok(dearest_first(list.map(found, team_row)))
    ByPerson -> named_people(context, found) |> result.map(dearest_first)
    ByConversation ->
      conversations(context, person, found) |> result.map(dearest_first)
  }
}

fn plain(row: spend_report.Row, label: fn(String) -> String) -> Row {
  Row(
    row.key,
    label(row.key),
    None,
    row.requests,
    row.settled_micro,
    row.held_micro,
    row.input_tokens,
    row.output_tokens,
  )
}

fn team_row(row: spend_report.Row) -> Row {
  let name = string.replace(row.key, "team/", "")
  let label = case name {
    "" -> "No team"
    _ -> name
  }
  Row(..plain(row, fn(_) { label }), key: name)
}

fn named_people(
  context: Context,
  found: List(spend_report.Row),
) -> Result(List(Row), Failure) {
  use names <- result.map(names(context) |> result.map_error(People))
  use row <- list.map(found)
  let id = string.replace(row.key, "person/", "")
  let label = case dict.get(names, id), api_keys.key_of_principal(id) {
    Ok(name), _ -> name
    Error(Nil), Ok(_) -> "A key for programs"
    Error(Nil), Error(_) if id == "" -> "No person"
    Error(Nil), Error(_) -> id
  }
  Row(..plain(row, fn(_) { label }), key: id)
}

/// The names of the people by id. People choose their names, and two may choose
/// the same one, so the start of the id goes with it.
pub fn names(context: Context) -> Result(Dict(String, String), people.Refusal) {
  use everybody <- result.map(people.everybody(context.people))
  everybody
  |> list.map(fn(listed) {
    let person = listed.person
    #(person.id, person.name <> " (" <> string.slice(person.id, 0, 8) <> ")")
  })
  |> dict.from_list
}

/// The turns of one person summed by the conversation that they are of. A turn
/// of no conversation of theirs goes into one row without a name.
fn conversations(
  context: Context,
  person: Person,
  found: List(spend_report.Row),
) -> Result(List(Row), Failure) {
  use of_turn <- result.try(
    turn_sessions.read(context.db, list.map(found, fn(row) { row.key }))
    |> result.map_error(Database),
  )
  use owned <- result.try(
    context.conversations.of_person(person.id) |> result.map_error(Database),
  )
  use scopes <- result.try(
    context.conversations.scopes(person.id) |> result.map_error(Rights),
  )
  let ids = dict.values(of_turn) |> list.unique
  use titled <- result.map(
    sessions.conversations.page_of(context.db, ids, None, list.length(ids))
    |> result.map_error(Database),
  )
  let titles =
    list.map(titled.entries, fn(entry) { #(entry.session_id, entry.title) })
    |> dict.from_list
  let mine = list.map(owned, fn(owned) { #(owned.0, owned) }) |> dict.from_list
  let named = fn(session_id) {
    let title = dict.get(titles, session_id)
    case dict.get(mine, session_id) {
      Ok(#(_, name, team)) -> {
        let may_open = case team {
          Some(team) -> list.contains(scopes, team)
          None -> True
        }
        case may_open, title {
          True, Ok(title) -> #(
            name,
            title,
            option.map(team, string.replace(_, "team/", "")),
          )
          True, Error(Nil) -> #("", "A removed conversation", None)
          False, _ -> #("", "Other work", None)
        }
      }
      // The local user calls a conversation that has no owner by its id.
      Error(Nil) ->
        case person.id == people.local_user.id, title {
          True, Ok(title) -> #(session_id, title, None)
          True, Error(Nil) | False, _ -> #("", "Other work", None)
        }
    }
  }
  found
  |> list.map(fn(found) {
    let #(key, label, team) = case dict.get(of_turn, found.key) {
      Ok(session_id) -> named(session_id)
      Error(Nil) -> #("", "Other work", None)
    }
    Row(..plain(found, fn(_) { label }), key:, team:)
  })
  |> list.group(fn(row) { #(row.key, row.label, row.team) })
  |> dict.values
  |> list.filter_map(fn(rows) { list.reduce(rows, add) })
}

fn add(a: Row, b: Row) -> Row {
  Row(
    ..a,
    requests: a.requests + b.requests,
    settled_micro: a.settled_micro + b.settled_micro,
    held_micro: a.held_micro + b.held_micro,
    input_tokens: a.input_tokens + b.input_tokens,
    output_tokens: a.output_tokens + b.output_tokens,
  )
}

fn dearest_first(rows: List(Row)) -> List(Row) {
  list.sort(rows, fn(a, b) {
    int.compare(b.settled_micro + b.held_micro, a.settled_micro + a.held_micro)
    |> order.break_tie(string.compare(a.label, b.label))
  })
}
