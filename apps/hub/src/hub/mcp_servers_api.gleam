//// The MCP servers of the company in the public API (ADR-0107): what an
//// administrator otherwise does with the command `server`. Nobody else sees
//// anything. A key goes in and never comes out. `mcp_server_draft` reads the
//// tools of a server that is not here yet.

import audit
import gleam/bool
import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/autonomy
import hub/context.{type Context, type McpTools}
import hub/gateway
import hub/record
import hub/reply
import mcp_hub
import people.{type Person}
import rights
import wisp.{type Request, type Response}

/// The scope of the servers that are managed here.
const scope = "company"

/// Why a request is not served.
type Stop {
  NotAdministrator(rights.Refusal)
  McpOff
  Refused(mcp_hub.CatalogRefusal)
  Invalid(field: String)
  HiddenText
}

/// Every server of the company, and what the page needs to change them.
pub fn index(
  _request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  let answer = {
    use Nil <- result.try(allow(context, person, "mcp.servers_read"))
    use teams <- result.try(teams(context, person))
    use servers <- result.map(case context.mcp {
      None -> Ok([])
      Some(mcp) ->
        mcp_hub.servers_of(mcp.catalog, mcp.keys, scope:)
        |> result.map_error(Refused)
    })
    reply.ok(
      [
        #("configured", json.bool(option.is_some(context.mcp))),
        #("autonomy", json.string(autonomy.text(context.autonomy))),
        #("teams", json.array(teams, json.string)),
        #("servers", json.array(servers, server_json)),
      ],
      200,
    )
  }
  either(answer)
}

/// Puts the server with this name into use, or its next version, for everybody
/// (`teams` is null) or for the named teams.
pub fn put(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  let name = string.concat(values)
  let wanted = {
    use text <- decode.field("text", decode.string)
    use teams <- decode.field(
      "teams",
      decode.optional(decode.list(decode.string)),
    )
    decode.success(#(text, teams))
  }
  use #(text, wanted) <- body(request, wanted)
  let answer = {
    use mcp <- result.try(managed(context, person))
    use audience <- result.try(audience(context, person, wanted))
    use <- bool.guard(gateway.hides(text), Error(HiddenText))
    use published <- result.map(
      mcp_hub.publish_server_for(
        mcp.catalog,
        scope:,
        name:,
        body: text,
        audience:,
        person: person.id,
      )
      |> result.map_error(Refused),
    )
    let #(version, changed) = case published {
      mcp_hub.Published(version:) -> #(version, True)
      mcp_hub.Unchanged(version:) -> #(version, False)
    }
    reply.ok(
      [#("version", json.int(version)), #("new_version", json.bool(changed))],
      200,
    )
  }
  either(answer)
}

/// Switches a server on or off for everybody.
pub fn switch(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  let name = string.concat(values)
  use on <- body(request, decode.at(["on"], decode.bool))
  let to = case on {
    True -> mcp_hub.on
    False -> mcp_hub.off
  }
  let answer = {
    use mcp <- result.try(managed(context, person))
    use Nil <- result.map(
      mcp_hub.switch_server(mcp.catalog, scope:, name:, to:, person: person.id)
      |> result.map_error(Refused),
    )
    reply.ok([#("on", json.bool(on))], 200)
  }
  either(answer)
}

/// Keeps the key of a server that everybody shares, or the secret of our client.
/// The server has to be on.
pub fn put_key(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  let name = string.concat(values)
  let wanted = {
    use header <- decode.field("header", decode.string)
    use value <- decode.field("value", decode.string)
    decode.success(#(header, value))
  }
  use #(header, value) <- body(request, wanted)
  let answer = {
    use mcp <- result.try(managed(context, person))
    use _ <- result.map(
      mcp_hub.keep_server_key(
        mcp.catalog,
        mcp.keys,
        scope:,
        server: name,
        header:,
        value:,
        person: person.id,
      )
      |> result.map_error(Refused),
    )
    wisp.response(204)
  }
  either(answer)
}

/// The same answer when there was no key.
pub fn forget_key(
  _request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  let name = string.concat(values)
  let answer = {
    use mcp <- result.try(managed(context, person))
    use _ <- result.map(
      mcp_hub.forget_server_key(
        mcp.keys,
        scope:,
        server: name,
        person: person.id,
      )
      |> result.map_error(Refused),
    )
    wisp.response(204)
  }
  either(answer)
}

/// Goes on for a change: an administrator, on an installation with MCP servers.
pub fn changing(
  context: Context,
  person: Person,
  next: fn(McpTools) -> Response,
) -> Response {
  case managed(context, person) {
    Ok(mcp) -> next(mcp)
    Error(stop) -> refuse(stop)
  }
}

/// Only an administrator of the company goes on. A refusal is in the action log.
fn allow(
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
          record.action(
            audit.Person(person.id),
            None,
            action,
            scope,
            audit.Denied,
          ),
        )
      False -> Nil
    }
    NotAdministrator(refusal)
  })
}

/// For a change: an administrator, on an installation with MCP servers.
fn managed(context: Context, person: Person) -> Result(McpTools, Stop) {
  use Nil <- result.try(allow(context, person, "mcp.server_changed"))
  option.to_result(context.mcp, McpOff)
}

/// The names of the teams of the company.
fn teams(context: Context, person: Person) -> Result(List(String), Stop) {
  rights.management(rights.postgres(context.db), person: person.id)
  |> result.map(fn(management) { management.teams })
  |> result.map_error(NotAdministrator)
}

fn audience(
  context: Context,
  person: Person,
  wanted: Option(List(String)),
) -> Result(mcp_hub.Audience, Stop) {
  case wanted {
    None -> Ok(mcp_hub.everybody)
    Some(wanted) -> {
      use teams <- result.try(teams(context, person))
      let wanted = list.unique(wanted)
      let known = list.all(wanted, list.contains(teams, _))
      use <- bool.guard(wanted == [] || !known, Error(Invalid("teams")))
      Ok(mcp_hub.only_teams(list.map(wanted, fn(team) { "team/" <> team })))
    }
  }
}

fn server_json(server: mcp_hub.ScopeServer) -> Json {
  let teams = case mcp_hub.teams_of(server.audience) {
    [] -> None
    teams ->
      Some(
        list.map(teams, fn(team) {
          case team {
            "team/" <> name -> name
            _ -> team
          }
        }),
      )
  }
  json.object([
    #("name", json.string(server.name)),
    #("on", json.bool(server.switch == mcp_hub.on)),
    #("teams", json.nullable(teams, json.array(_, json.string))),
    #("text", json.nullable(server.text, json.string)),
    #("key_header", json.nullable(server.key_header, json.string)),
  ])
}

fn body(
  request: Request,
  decoder: Decoder(value),
  next: fn(value) -> Response,
) -> Response {
  use body <- wisp.require_json(request)
  case decode.run(body, decoder) {
    Ok(value) -> next(value)
    Error(_) -> reply.problem("invalid_body", 422)
  }
}

fn either(answer: Result(Response, Stop)) -> Response {
  case answer {
    Ok(response) -> response
    Error(stop) -> refuse(stop)
  }
}

fn refuse(stop: Stop) -> Response {
  case stop {
    NotAdministrator(rights.Denied) -> reply.problem("forbidden", 403)
    NotAdministrator(rights.TryAgain) -> reply.problem("try_again", 503)
    NotAdministrator(rights.Invalid(_))
    | NotAdministrator(rights.NotFound)
    | NotAdministrator(rights.TeamExists)
    | NotAdministrator(rights.RoleChanged)
    | NotAdministrator(rights.LastAdministrator)
    | NotAdministrator(rights.AdministratorExists)
    | NotAdministrator(rights.Failed(_)) ->
      reply.defect("mcp servers: " <> string.inspect(stop))
    McpOff -> reply.problem("mcp_off", 409)
    Invalid(field:) -> reply.problem("invalid_" <> field, 422)
    HiddenText -> reply.problem("hidden_text", 422)
    Refused(refusal) -> refused(refusal)
  }
}

fn refused(refusal: mcp_hub.CatalogRefusal) -> Response {
  case refusal {
    mcp_hub.BadServerName -> reply.problem("invalid_server_name", 422)
    mcp_hub.BadServer(problem:) -> explained("invalid_server", problem)
    mcp_hub.ServerNameTaken -> reply.problem("server_name_taken", 409)
    mcp_hub.NoSuchServer | mcp_hub.NoSuchTool ->
      reply.problem("server_off", 404)
    mcp_hub.BadHeader -> reply.problem("invalid_header", 422)
    mcp_hub.BadKey -> reply.problem("invalid_key", 422)
    mcp_hub.PersonalKeys -> reply.problem("personal_keys", 409)
    mcp_hub.CatalogUnavailable -> reply.problem("try_again", 503)
    mcp_hub.NotConnected(_)
    | mcp_hub.CatalogBroken(_)
    | mcp_hub.SecretStoreUnavailable ->
      reply.defect("mcp servers: " <> string.inspect(refusal))
  }
}

/// A refusal with words that say what is wrong with what the person wrote.
fn explained(code: String, problem: String) -> Response {
  reply.ok(
    [#("error", json.string(code)), #("problem", json.string(problem))],
    422,
  )
}
