//// Making a key for a program (ADR-0065): a person for themself, and an
//// administrator for a team. The secret is in this answer and in no other.

import api_keys
import gleam/dynamic/decode.{type Decoder}
import gleam/json
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context, Context}
import hub/key_answers
import hub/person_answers
import hub/reply
import hub/turn_access
import hub/written_agent
import people.{type Person}
import pog
import rights
import storage
import wisp.{type Request, type Response}

const day_seconds = 86_400

const longest_days = 366

type Wanted {
  Wanted(
    name: String,
    team: Option(String),
    agent: Option(String),
    days: Int,
    limit_micro: Int,
  )
}

/// A key of the person, for their own agent or for the one of a team of theirs.
pub fn create(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  make(request, context, person, api_keys.Person(person.id))
}

/// A key that belongs to a team and to no person. It spends the money of the
/// team, so it takes an administrator.
pub fn create_of_team(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  let store = rights.postgres(context.db)
  case values {
    [team] ->
      case rights.management(store, person: person.id) {
        Ok(rights.Management(team_creation: rights.Permitted, ..)) ->
          make(request, context, person, api_keys.Team(team))
        Ok(rights.Management(team_creation: rights.NotPermitted, ..)) ->
          reply.problem("forbidden", 403)
        Error(refusal) -> person_answers.refused(refusal)
      }
    _ -> wisp.not_found()
  }
}

/// A repeat with the same idempotency key gives the same key a new secret, as
/// long as no program has used the one before.
fn make(
  request: Request,
  context: Context,
  person: Person,
  owner: api_keys.Owner,
) -> Response {
  use request_key <- turn_access.require_key(request)
  use wanted <- key_answers.body(request, wanted_decoder())
  let Wanted(name:, team:, agent:, days:, limit_micro:) = wanted
  use <- key_answers.valid(days >= 1 && days <= longest_days, "invalid_days")
  use <- key_answers.valid(key_answers.is_limit(limit_micro), "invalid_limit")
  let team = case owner {
    api_keys.Person(_) -> team
    api_keys.Team(name) -> Some(name)
  }
  let created = {
    use tx <- storage.transaction(
      context.db,
      on_failure: key_answers.not_stored,
    )
    use Nil <- result.try(exists(tx, team))
    use created <- result.try(
      api_keys.create(
        tx,
        owner:,
        request_key:,
        name:,
        team:,
        agent:,
        seconds: days * day_seconds,
      )
      |> result.map_error(not_created),
    )
    let principal = created.principal
    use Nil <- result.try(case owner, team {
      api_keys.Team(name), _ -> join(tx, person, principal, name)
      api_keys.Person(_), Some(name) -> belongs(tx, principal, name)
      api_keys.Person(_), None -> Ok(Nil)
    })
    let inside = Context(..context, db: tx)
    use Nil <- result.try(may_ask(inside, principal, team, agent))
    let event = "key.created"
    key_answers.set_limit(tx, context, person, created.id, event, limit_micro)
    |> result.replace(created)
  }
  created
  |> result.map(fn(created) {
    [
      #("id", json.string(created.id)),
      #("secret", json.string(created.secret)),
      #("expires_at", key_answers.time(created.expires_at)),
    ]
    |> reply.ok(200)
  })
  |> key_answers.either
}

fn exists(tx: pog.Connection, team: Option(String)) -> Result(Nil, Response) {
  case team {
    None -> Ok(Nil)
    Some(name) ->
      case rights.scope_exists(rights.postgres(tx), scope: "team/" <> name) {
        Ok(True) -> Ok(Nil)
        Ok(False) -> Error(reply.problem("unknown_team", 404))
        Error(refusal) -> Error(no_team(refusal))
      }
  }
}

/// A repeat by another administrator is a request of somebody else.
fn join(
  tx: pog.Connection,
  person: Person,
  principal: String,
  team: String,
) -> Result(Nil, Response) {
  rights.change_role(
    rights.in_transaction(tx),
    scope: "team/" <> team,
    member: principal,
    role: Some(rights.Member),
    seen: 0,
    person: person.id,
  )
  |> result.replace(Nil)
  |> result.map_error(fn(refusal) {
    case refusal == rights.RoleChanged {
      True -> reply.problem("idempotency_key_reused", 409)
      False -> no_team(refusal)
    }
  })
}

/// The team and the agent that the key asks have to be there for its principal
/// now. The key gives neither: both are checked again when a program asks.
fn belongs(
  tx: pog.Connection,
  principal: String,
  team: String,
) -> Result(Nil, Response) {
  rights.check(
    rights.postgres(tx),
    person: principal,
    action: rights.Use,
    scope: "team/" <> team,
  )
  |> result.map_error(no_team)
}

fn may_ask(
  context: Context,
  principal: String,
  team: Option(String),
  agent: Option(String),
) -> Result(Nil, Response) {
  let scope = option.map(team, fn(team) { "team/" <> team })
  case agent {
    None -> Ok(Nil)
    Some(agent) ->
      written_agent.may_choose(context, principal, scope, agent)
      |> result.replace(Nil)
      |> result.map_error(fn(stop) {
        case stop {
          written_agent.NotThere -> reply.problem("unknown_agent", 404)
          written_agent.Unknown -> reply.problem("try_again", 503)
        }
      })
  }
}

/// Whether a team exists is not told either.
fn no_team(refusal: rights.Refusal) -> Response {
  case refusal {
    rights.NotFound | rights.Denied | rights.Invalid(_) ->
      reply.problem("unknown_team", 404)
    rights.TeamExists
    | rights.RoleChanged
    | rights.LastAdministrator
    | rights.AdministratorExists
    | rights.TryAgain
    | rights.Failed(_) -> person_answers.refused(refusal)
  }
}

fn wanted_decoder() -> Decoder(Wanted) {
  let text = decode.optional(stored_text())
  use name <- decode.field("name", decode.string)
  use team <- decode.optional_field("team", None, text)
  use agent <- decode.optional_field("agent", None, text)
  use days <- decode.field("days", decode.int)
  use limit_micro <- decode.field("limit_micro", decode.int)
  decode.success(Wanted(name:, team:, agent:, days:, limit_micro:))
}

/// PostgreSQL cannot store the null character.
fn stored_text() -> Decoder(String) {
  use text <- decode.then(decode.string)
  case string.contains(text, "\u{0000}") {
    True -> decode.failure("", "a text without the null character")
    False -> decode.success(text)
  }
}

fn not_created(reason: api_keys.NotCreated) -> Response {
  case reason {
    api_keys.InvalidName -> reply.problem("invalid_name", 422)
    api_keys.InvalidPeriod -> reply.problem("invalid_days", 422)
    api_keys.TooMany -> reply.problem("too_many_keys", 409)
    api_keys.RequestKeyReused -> reply.problem("idempotency_key_reused", 409)
    api_keys.CreateTrouble(problem) -> key_answers.trouble(problem)
  }
}
