//// Spend and limits in the public API. `hub/spend_report_view` and
//// `hub/spend_limits` decide who may see and change what; these routes only
//// read the request and write the answer.

import gleam/dynamic/decode
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/time/calendar
import hub/context.{type Context}
import hub/reply
import hub/spend_limits
import hub/spend_report_view
import people.{type Person}
import rights
import storage
import usage
import wisp.{type Request, type Response}

/// A million dollars. Anything above it is a slip.
const highest_limit = 1_000_000_000_000

/// What counts for the own limit of the person: every model request of their
/// conversations, also of the agent of a team and of their keys. Also what else
/// they may see, and the limits that are near.
pub fn mine(
  _request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  let account = "person/" <> person.id
  case usage.account_spend(context.db, account, context.period) {
    Ok(#(limit, settled, held)) ->
      case spend_report_view.sees(context, person) {
        Error(refusal) -> refuse_rights(refusal)
        Ok(seen) ->
          case spend_limits.warnings(context, person, seen) {
            Error(failure) -> refuse_limit(failure)
            Ok(warnings) ->
              reply.ok(
                [
                  #("limit_micro", json.nullable(limit, json.int)),
                  #("settled_micro", json.int(settled)),
                  #("held_micro", json.int(held)),
                  #("company", json.bool(seen.company)),
                  #("teams", json.array(seen.teams, json.string)),
                  #("warnings", json.array(warnings, warning_json)),
                ],
                200,
              )
          }
      }
    Error(failure) -> not_read(failure)
  }
}

fn warning_json(warning: spend_limits.Warning) -> Json {
  let #(whose, team) = case warning.whose {
    spend_limits.OwnLimit -> #("own", None)
    spend_limits.TeamLimit(name) -> #("team", Some(name))
    spend_limits.InstallationLimit -> #("installation", None)
  }
  let state = case warning.state {
    spend_limits.Near -> "near"
    spend_limits.Reached -> "reached"
  }
  json.object([
    #("limit", json.string(whose)),
    #("team", json.nullable(team, json.string)),
    #("period", json.string(every_text(warning.every))),
    #("state", json.string(state)),
  ])
}

fn every_text(every: spend_limits.Every) -> String {
  case every {
    spend_limits.Never -> "all"
    spend_limits.Day -> "day"
    spend_limits.Month -> "month"
  }
}

fn every(text: String) -> Option(spend_limits.Every) {
  case text {
    "all" -> Some(spend_limits.Never)
    "day" -> Some(spend_limits.Day)
    "month" -> Some(spend_limits.Month)
    _ -> None
  }
}

/// `scope` is `own`, `company` or `team/<name>`, `by` says what a row is, and
/// `since` is the first day in UTC that counts.
pub fn report(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  let query = wisp.get_query(request)
  let asked = fn(name, otherwise) {
    list.key_find(query, name) |> result.unwrap(otherwise)
  }
  let since = list.key_find(query, "since") |> option.from_result
  case
    scope(asked("scope", "own")),
    by(asked("by", "day")),
    option.map(since, is_day)
  {
    None, _, _ -> reply.problem("invalid_scope", 422)
    _, None, _ -> reply.problem("invalid_by", 422)
    _, _, Some(False) -> reply.problem("invalid_since", 422)
    Some(scope), Some(by), _ ->
      case spend_report_view.read(context, person, scope, by, since) {
        Ok(rows) -> reply.ok([#("rows", json.array(rows, row_json))], 200)
        Error(failure) -> refuse_report(failure)
      }
  }
}

/// A day of the calendar as `2026-12-01`.
fn is_day(text: String) -> Bool {
  case string.split(text, "-") |> list.map(int.parse), string.length(text) {
    [Ok(year), Ok(month), Ok(day)], 10 if year >= 1 ->
      case calendar.month_from_int(month) {
        Ok(month) -> calendar.is_valid_date(calendar.Date(year:, month:, day:))
        Error(Nil) -> False
      }
    _, _ -> False
  }
}

fn scope(text: String) -> Option(spend_report_view.Scope) {
  case text {
    "own" -> Some(spend_report_view.Own)
    "company" -> Some(spend_report_view.Company)
    "team/" <> name -> Some(spend_report_view.Team(name))
    _ -> None
  }
}

fn by(text: String) -> Option(spend_report_view.By) {
  case text {
    "model" -> Some(spend_report_view.ByModel)
    "day" -> Some(spend_report_view.ByDay)
    "month" -> Some(spend_report_view.ByMonth)
    "conversation" -> Some(spend_report_view.ByConversation)
    "person" -> Some(spend_report_view.ByPerson)
    "team" -> Some(spend_report_view.ByTeam)
    _ -> None
  }
}

fn row_json(row: spend_report_view.Row) -> Json {
  json.object([
    #("key", json.string(row.key)),
    #("label", json.string(row.label)),
    #("team", json.nullable(row.team, json.string)),
    #("requests", json.int(row.requests)),
    #("settled_micro", json.int(row.settled_micro)),
    #("held_micro", json.int(row.held_micro)),
    #("input_tokens", json.int(row.input_tokens)),
    #("output_tokens", json.int(row.output_tokens)),
  ])
}

pub fn limits(
  _request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  case spend_limits.list(context, person) {
    Ok(#(may_change, limits)) ->
      reply.ok(
        [
          #("may_change", json.bool(may_change)),
          #("limits", json.array(limits, limit_json)),
        ],
        200,
      )
    Error(failure) -> refuse_limit(failure)
  }
}

fn limit_json(limit: spend_limits.Limit) -> Json {
  let kind = case limit.kind {
    spend_limits.OfPerson -> "person"
    spend_limits.OfTeam -> "team"
  }
  json.object([
    #("kind", json.string(kind)),
    #("id", json.string(limit.id)),
    #("name", json.string(limit.name)),
    #("limit_micro", json.nullable(limit.ever.limit_micro, json.int)),
    #("used_micro", json.int(limit.ever.used_micro)),
    #("day", amount_json(limit.day)),
    #("month", amount_json(limit.month)),
  ])
}

fn amount_json(amount: spend_limits.Amount) -> Json {
  json.object([
    #("limit_micro", json.nullable(amount.limit_micro, json.int)),
    #("used_micro", json.int(amount.used_micro)),
  ])
}

/// The body names the new limit, `null` for none, and how often it starts over:
/// never without `period`.
pub fn put_limit(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  case values {
    ["person", id] -> put(request, context, person, spend_limits.OfPerson, id)
    ["team", name] -> put(request, context, person, spend_limits.OfTeam, name)
    _ -> wisp.not_found()
  }
}

fn put(
  request: Request,
  context: Context,
  person: Person,
  kind: spend_limits.Kind,
  id: String,
) -> Response {
  use body <- wisp.require_json(request)
  let decoder = {
    use limit <- decode.field("limit_micro", decode.optional(decode.int))
    use period <- decode.optional_field("period", "all", decode.string)
    decode.success(#(limit, every(period)))
  }
  case decode.run(body, decoder) {
    Error(_) | Ok(#(_, None)) -> reply.problem("invalid_body", 422)
    Ok(#(limit, Some(every))) ->
      case valid(limit) {
        False -> reply.problem("invalid_limit", 422)
        True ->
          case spend_limits.set(context, person, kind, id, every, limit) {
            Ok(Nil) -> wisp.no_content()
            Error(failure) -> refuse_limit(failure)
          }
      }
  }
}

fn valid(limit: Option(Int)) -> Bool {
  case limit {
    None -> True
    Some(limit) -> limit >= 0 && limit <= highest_limit
  }
}

fn refuse_report(failure: spend_report_view.Failure) -> Response {
  case failure {
    spend_report_view.Forbidden -> reply.problem("forbidden", 403)
    spend_report_view.UnknownTeam -> reply.problem("unknown_team", 404)
    spend_report_view.NotByThis -> reply.problem("invalid_by", 422)
    spend_report_view.NotRecorded -> reply.problem("try_again", 503)
    spend_report_view.Rights(refusal) -> refuse_rights(refusal)
    spend_report_view.People(refusal) -> refuse_people(refusal)
    spend_report_view.Database(failure) -> not_read(failure)
  }
}

fn refuse_limit(failure: spend_limits.Failure) -> Response {
  case failure {
    spend_limits.Forbidden -> reply.problem("forbidden", 403)
    spend_limits.UnknownPerson -> reply.problem("unknown_person", 404)
    spend_limits.UnknownTeam -> reply.problem("unknown_team", 404)
    spend_limits.Rights(refusal) -> refuse_rights(refusal)
    spend_limits.People(refusal) -> refuse_people(refusal)
    spend_limits.Money(refusal) ->
      case refusal == usage.TryAgain {
        True -> reply.problem("try_again", 503)
        False -> reply.defect("limit: " <> string.inspect(refusal))
      }
    spend_limits.Database(failure) -> not_read(failure)
  }
}

fn refuse_rights(refusal: rights.Refusal) -> Response {
  case refusal {
    rights.TryAgain -> reply.problem("try_again", 503)
    rights.NotFound
    | rights.Denied
    | rights.Invalid(_)
    | rights.TeamExists
    | rights.RoleChanged
    | rights.LastAdministrator
    | rights.AdministratorExists
    | rights.Failed(_) -> reply.defect("spend: " <> string.inspect(refusal))
  }
}

fn refuse_people(refusal: people.Refusal) -> Response {
  case refusal {
    people.TryAgain(_) -> reply.problem("try_again", 503)
    people.NotSignedIn
    | people.AttemptRefused
    | people.ProviderRefused(_)
    | people.PersonDisabled
    | people.AwaitingApproval
    | people.UnknownPerson
    | people.LocalUser
    | people.Failed(_) -> reply.defect("spend: " <> string.inspect(refusal))
  }
}

fn not_read(failure: storage.Failure) -> Response {
  case failure {
    storage.Unavailable -> reply.problem("try_again", 503)
    storage.Constraint(_) | storage.Defect(_) ->
      reply.defect("spend: " <> string.inspect(failure))
  }
}
