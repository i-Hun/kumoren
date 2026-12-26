//// The wiki in the public API (ADR-0112). A person reads and writes their own
//// pages and those of the teams in which they work; a page that they may not
//// see looks as if it did not exist. No program may: a key opens no wiki.

import gleam/bool
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/gateway
import hub/reply
import hub/wiki_reach
import hub/wiki_view
import people.{type Person}
import rights
import storage
import wiki
import wiki_page.{type Head, type Version, Page} as page
import wisp.{type Request, type Response}

/// The most pages of one list.
const list_limit = 200

/// The own pages, or with `team` those of that team; with `q` only those that
/// hold every word of it.
pub fn index(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  let query = wisp.get_query(request)
  let wanted = list.key_find(query, "team") |> option.from_result
  use scope <- place(context, person, wanted)
  let words = list.key_find(query, "q") |> result.unwrap("")
  use <- bool.guard(
    string.length(words) > 1000,
    reply.problem("invalid_q", 422),
  )
  case
    wiki.pages(
      context.db,
      scopes: [scope],
      sections: page.EverySection,
      query: words,
      limit: list_limit,
    )
  {
    Ok(pages) -> reply.ok([#("pages", json.array(pages, wiki_view.head))], 200)
    Error(refusal) -> refused(refusal)
  }
}

/// A new page, own or with `team` one of that team.
pub fn create(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  use body <- wisp.require_json(request)
  let decoder = {
    use team <- decode.optional_field(
      "team",
      None,
      decode.map(decode.string, Some),
    )
    use kind <- decode.field("kind", wiki_view.kind_decoder())
    use agent <- decode.optional_field("agent", "", decode.string)
    use title <- decode.field("title", decode.string)
    use statements <- decode.field("statements", wiki_view.statements_decoder())
    decode.success(#(team, kind, agent, title, statements))
  }
  case decode.run(body, decoder) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(#(team, kind, agent, title, statements)) -> {
      use scope <- place(context, person, team)
      use Nil <- allowed(context, person, scope, rights.Write)
      use statements <- checked(title, statements, person, [])
      let subject = wiki.Subject(scope:, kind:, agent:, title:)
      case wiki.create(context.db, subject, statements, person: person.id) {
        Ok(id) -> reply.ok([#("id", json.string(id))], 201)
        Error(refusal) -> refused(refusal)
      }
    }
  }
}

/// One page with the sources of its statements and its versions.
pub fn read(
  _request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use id, scopes <- one(context, person, values)
  case wiki.read(context.db, id, scopes:, sections: page.EverySection) {
    Error(refusal) -> refused(refusal)
    Ok(Page(head:, history:)) -> {
      let may = fn(action) {
        case head.scope {
          "team/" <> _ ->
            rights.check(
              rights.postgres(context.db),
              person: person.id,
              action:,
              scope: head.scope,
            )
            == Ok(Nil)
          _ -> True
        }
      }
      reply.ok(
        list.append(wiki_view.head_fields(head), [
          #("may_edit", json.bool(may(rights.Write))),
          #("may_delete", json.bool(may(rights.Publish))),
          #(
            "history",
            json.array(history, wiki_view.version(context, person, _)),
          ),
        ]),
        200,
      )
    }
  }
}

/// `seen` is the version that the person changed: a change that was made
/// meanwhile is not lost.
pub fn write(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use body <- wisp.require_json(request)
  let decoder = {
    use seen <- decode.field("seen", decode.int)
    use title <- decode.field("title", decode.string)
    use statements <- decode.field("statements", wiki_view.statements_decoder())
    decode.success(#(seen, title, statements))
  }
  case decode.run(body, decoder) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(#(seen, title, statements)) -> {
      use id, scopes <- one(context, person, values)
      use head, current <- found(context, id, scopes)
      use Nil <- allowed(context, person, head.scope, rights.Write)
      use <- bool.guard(current.number != seen, refused(wiki.Overtaken))
      use statements <- checked(title, statements, person, current.statements)
      wiki.save(
        context.db,
        id,
        scopes:,
        seen:,
        title:,
        statements:,
        person: person.id,
      )
      |> done
    }
  }
}

/// Only an unchanged statement may name another person as its source.
fn checked(
  title: String,
  statements: List(#(String, String)),
  person: Person,
  current: List(page.Statement),
  next: fn(List(#(String, String))) -> Response,
) -> Response {
  use <- bool.guard(gateway.hides(title), refused(wiki.Invalid("title")))
  use <- bool.guard(
    list.any(statements, fn(one) {
      gateway.hides(one.0) || gateway.hides(one.1)
    }),
    refused(wiki.Invalid("statements")),
  )
  let own = "person:" <> person.id
  next(
    list.map(statements, fn(one) {
      let #(text, source) = one
      case string.trim(source) {
        "person:" <> _ ->
          case
            list.any(current, fn(old) {
              old.text == text && old.source == source
            })
          {
            True -> one
            False -> #(text, own)
          }
        _ if source == "" -> #(text, own)
        _ -> one
      }
    }),
  )
}

/// An own page, or one of a team for its lead. No automatic writer makes it
/// again.
pub fn delete(
  _request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use id, scopes <- one(context, person, values)
  use head, _ <- found(context, id, scopes)
  use Nil <- allowed(context, person, head.scope, rights.Publish)
  wiki.delete(context.db, id, scopes:) |> done
}

/// Hands `next` the page that the path names and every wiki that is on and that
/// the person may see.
fn one(
  context: Context,
  person: Person,
  values: List(String),
  next: fn(String, List(String)) -> Response,
) -> Response {
  case values {
    [id] -> {
      use teams <- reached(wiki_reach.teams(context, person.id))
      let every = [wiki_reach.personal(person.id), ..teams]
      use scopes <- reached(wiki_reach.on(context, every))
      next(id, scopes)
    }
    _ -> wisp.not_found()
  }
}

fn found(
  context: Context,
  id: String,
  scopes: List(String),
  next: fn(Head, Version) -> Response,
) -> Response {
  case wiki.read(context.db, id, scopes:, sections: page.EverySection) {
    Ok(Page(head:, history: [current, ..])) -> next(head, current)
    Ok(Page(history: [], ..)) -> refused(wiki.NotFound)
    Error(refusal) -> refused(refusal)
  }
}

/// The scope of the own wiki, or of a team of the person, if it is on.
fn place(
  context: Context,
  person: Person,
  team: Option(String),
  next: fn(String) -> Response,
) -> Response {
  let named = fn(scope) {
    use on <- reached(wiki_reach.on(context, [scope]))
    case on {
      [] -> reply.problem("wiki_off", 404)
      _ -> next(scope)
    }
  }
  case team {
    None -> named(wiki_reach.personal(person.id))
    Some(team) -> own_team(context, person, team, named)
  }
}

pub fn own_team(
  context: Context,
  person: Person,
  team: String,
  next: fn(String) -> Response,
) -> Response {
  use teams <- reached(wiki_reach.teams(context, person.id))
  let scope = "team/" <> team
  case list.contains(teams, scope) {
    True -> next(scope)
    False -> reply.problem("unknown_team", 404)
  }
}

/// A personal scope here is always the own one.
fn allowed(
  context: Context,
  person: Person,
  scope: String,
  action: rights.Action,
  next: fn(Nil) -> Response,
) -> Response {
  case scope {
    "team/" <> _ ->
      case
        rights.check(
          rights.postgres(context.db),
          person: person.id,
          action:,
          scope:,
        )
      {
        Ok(Nil) -> next(Nil)
        Error(refusal) -> denied(refusal)
      }
    _ -> next(Nil)
  }
}

pub fn reached(
  answer: Result(a, wiki_reach.Unread),
  next: fn(a) -> Response,
) -> Response {
  case answer {
    Ok(found) -> next(found)
    Error(wiki_reach.RightsUnread(refusal)) -> denied(refusal)
    Error(wiki_reach.WikiUnread(refusal)) -> refused(refusal)
  }
}

pub fn denied(refusal: rights.Refusal) -> Response {
  case refusal {
    rights.Denied -> reply.problem("forbidden", 403)
    rights.Failed(detail) -> reply.defect("wiki: " <> detail)
    rights.Invalid(_)
    | rights.NotFound
    | rights.TeamExists
    | rights.RoleChanged
    | rights.LastAdministrator
    | rights.AdministratorExists
    | rights.TryAgain -> reply.problem("try_again", 503)
  }
}

fn done(result: Result(Nil, wiki.Refusal)) -> Response {
  case result {
    Ok(Nil) -> wisp.response(204)
    Error(refusal) -> refused(refusal)
  }
}

pub fn refused(refusal: wiki.Refusal) -> Response {
  case refusal {
    wiki.NotFound -> reply.problem("unknown_page", 404)
    wiki.Invalid(field:) -> reply.problem("invalid_" <> field, 422)
    wiki.Overtaken -> reply.problem("changed", 409)
    wiki.Exists(id) ->
      reply.ok(
        [#("error", json.string("page_exists")), #("id", json.string(id))],
        409,
      )
    wiki.Deleted -> reply.problem("page_deleted", 409)
    wiki.Failed(storage.Unavailable) -> reply.problem("try_again", 503)
    wiki.Failed(storage.Constraint(detail))
    | wiki.Failed(storage.Defect(detail)) -> reply.defect("wiki: " <> detail)
  }
}
