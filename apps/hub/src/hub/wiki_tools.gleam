//// The wiki tools of a turn (ADR-0112): the agent searches and reads pages with
//// the rights of the person who asks. The agent of a team conversation sees the
//// pages of its team alone.

import api_keys
import gleam/dict
import gleam/dynamic/decode
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp.{type Timestamp}
import hub/access
import hub/context.{type Context}
import hub/held_call.{type Call}
import hub/key_session
import hub/send_reply
import hub/turn_access
import hub/wiki_reach
import identity.{type Grant}
import wiki
import wiki_page.{type Head, Page} as page
import wisp.{type Response}

pub const search_tool = "wiki_search"

pub const read_tool = "wiki_read"

/// The most pages that the model gets from one search.
const found_limit = 10

const search_shape =
  "not done: the arguments must be an object with the string \"query\" alone, of up to 1000 characters; an empty one lists the pages"

const read_shape =
  "not done: the arguments must be an object with the string \"id\" alone"

const nothing_found = "nothing found"

const no_page = "no such page"

const unavailable = "the wiki cannot be read now"

pub fn is_ours(tool: String) -> Bool {
  tool == search_tool || tool == read_tool
}

/// Both, or none: with no wiki that the conversation may see, where reports are
/// compared, and for a program with a key of a person, which opens nothing of
/// that person (ADR-0065).
pub fn offered(
  context: Context,
  session_id: String,
  person: String,
  team: Option(String),
) -> Result(List(String), access.Obstacle) {
  case context.reports {
    [] -> {
      use by_key <- result.try(by_key(context, session_id, team))
      case by_key, scopes(context, person, team) {
        True, _ -> Ok([])
        False, Ok([]) -> Ok([])
        False, Ok(_) -> Ok([search_tool, read_tool])
        False, Error(unread) -> {
          wisp.log_warning(wiki_reach.detail(unread))
          Error(access.Unknown)
        }
      }
    }
    _ -> Ok([])
  }
}

fn by_key(
  context: Context,
  session_id: String,
  team: Option(String),
) -> Result(Bool, access.Obstacle) {
  case team {
    Some(_) -> Ok(False)
    None ->
      case api_keys.payer(context.db, session_id:) {
        Ok(payer) -> Ok(option.is_some(payer))
        Error(trouble) -> {
          key_session.log(trouble)
          Error(access.Unknown)
        }
      }
  }
}

fn scopes(
  context: Context,
  person: String,
  team: Option(String),
) -> Result(List(String), wiki_reach.Unread) {
  case team {
    Some(team) -> wiki_reach.on(context, [team])
    None -> {
      use teams <- result.try(wiki_reach.teams(context, person))
      wiki_reach.on(context, [wiki_reach.personal(person), ..teams])
    }
  }
}

/// Runs a call of one of our tools that the grant of the turn has. The rights
/// and switches are those of now, not of the claim.
pub fn run(context: Context, call: Call) -> Response {
  use right <- turn_access.require_claim(context, call.grant)
  case scopes(context, right.person, right.team) {
    Error(unread) -> {
      wisp.log_warning(wiki_reach.detail(unread))
      send_reply.done(unavailable)
    }
    Ok(scopes) ->
      case call.tool == search_tool {
        True -> search(context, call, scopes)
        False -> read(context, call, scopes)
      }
  }
}

/// The section of the agent that answers, if people wrote it.
fn section(grant: Grant) -> page.Sections {
  case grant.written_agent {
    Some(version) ->
      case string.split_once(version, ":") {
        Ok(#(agent, _)) -> page.SectionOf(agent)
        Error(_) -> page.SectionOf(version)
      }
    None -> page.SectionOf("")
  }
}

fn search(context: Context, call: Call, scopes: List(String)) -> Response {
  case argument(call.arguments, "query") {
    Ok(query) ->
      case string.length(query) <= 1000 {
        False -> send_reply.done(search_shape)
        True ->
          send_reply.done(
            case
              wiki.pages(
                context.db,
                scopes:,
                sections: section(call.grant),
                query:,
                limit: found_limit,
              )
            {
              Ok([]) -> nothing_found
              Ok(pages) -> json.array(pages, listed) |> json.to_string
              Error(refusal) -> unread(refusal)
            },
          )
      }
    Error(_) -> send_reply.done(search_shape)
  }
}

fn read(context: Context, call: Call, scopes: List(String)) -> Response {
  case argument(call.arguments, "id") {
    Ok(id) ->
      send_reply.done(
        case wiki.read(context.db, id, scopes:, sections: section(call.grant)) {
          Ok(Page(head:, history: [current, ..])) ->
            json.object(
              list.append(fields(head), [
                #(
                  "statements",
                  json.array(current.statements, fn(one) {
                    json.object([
                      #("text", json.string(one.text)),
                      #("source", json.string(one.source)),
                    ])
                  }),
                ),
              ]),
            )
            |> json.to_string
          Ok(Page(history: [], ..)) -> no_page
          Error(wiki.NotFound) -> no_page
          Error(wiki.Invalid(_) as refusal)
          | Error(wiki.Overtaken as refusal)
          | Error(wiki.Exists(_) as refusal)
          | Error(wiki.Deleted as refusal)
          | Error(wiki.Failed(_) as refusal) -> unread(refusal)
        },
      )
    Error(_) -> send_reply.done(read_shape)
  }
}

/// The turn goes on without the wiki; only the log hears why.
fn unread(refusal: wiki.Refusal) -> String {
  wisp.log_warning("wiki: " <> string.inspect(refusal))
  unavailable
}

fn argument(
  arguments: String,
  name: String,
) -> Result(String, json.DecodeError) {
  json.parse(arguments, {
    use value <- decode.field(name, decode.string)
    use fields <- decode.then(decode.dict(decode.string, decode.dynamic))
    case dict.size(fields) == 1 {
      True -> decode.success(value)
      False -> decode.failure(value, "no other fields")
    }
  })
}

fn listed(head: Head) -> Json {
  json.object(fields(head))
}

fn fields(head: Head) -> List(#(String, Json)) {
  let from = case head.scope {
    "team/" <> _ -> head.scope
    _ -> "you"
  }
  [
    #("id", json.string(head.id)),
    #("from", json.string(from)),
    #("kind", json.string(page.kind_to_string(head.kind))),
    #("title", json.string(head.title)),
    #("confirmed", json.string(day(head.confirmed_at))),
  ]
}

fn day(at: Timestamp) -> String {
  timestamp.to_rfc3339(at, calendar.utc_offset)
  |> string.slice(at_index: 0, length: 10)
}
