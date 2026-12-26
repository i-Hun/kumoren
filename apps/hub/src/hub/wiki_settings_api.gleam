//// The switches of the wiki in the public API (ADR-0112): of the installation,
//// of a team and of a person.

import gleam/dynamic/decode
import gleam/json
import gleam/list
import hub/context.{type Context}
import hub/reply
import hub/wiki_api
import hub/wiki_reach
import hub/wiki_view
import people.{type Person}
import rights
import storage
import wiki
import wiki_collection
import wisp.{type Request, type Response}

/// Which wikis are on and which switches the person may change.
pub fn read(
  _request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  use teams <- wiki_api.reached(wiki_reach.teams(context, person.id))
  use status <- collected(wiki_collection.status(context.db, person.id))
  let own = wiki_reach.personal(person.id)
  let every = [wiki_reach.installation, own, ..teams]
  case wiki.enabled(context.db, every) {
    Error(refusal) -> wiki_api.refused(refusal)
    Ok(on) -> {
      let installed = list.contains(on, wiki_reach.installation)
      reply.ok(
        [
          #(
            "installation",
            wiki_view.switch(
              installed,
              may_switch(context, person, "installation"),
            ),
          ),
          #("personal", wiki_view.switch(list.contains(on, own), Ok(Nil))),
          #(
            "collection",
            json.object([
              #("paused", json.bool(status.paused)),
              #("last_at", json.string(status.last_at)),
              #("changes", json.int(status.changes)),
              #("tokens", json.int(status.tokens)),
              #(
                "pages",
                json.array(status.pages, fn(page) {
                  json.object([
                    #("id", json.string(page.0)),
                    #("title", json.string(page.1)),
                  ])
                }),
              ),
            ]),
          ),
          #(
            "teams",
            json.array(teams, fn(scope) {
              json.object([
                #("team", json.string(wiki_view.team_name(scope))),
                #("enabled", json.bool(list.contains(on, scope))),
                #(
                  "may_change",
                  json.bool(may_switch(context, person, scope) == Ok(Nil)),
                ),
              ])
            }),
          ),
        ],
        200,
      )
    }
  }
}

/// The installation switch is for an administrator, the one of a team for its
/// lead, and everyone switches their own.
pub fn write(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  use body <- wisp.require_json(request)
  let decoder = {
    use enabled <- decode.field("enabled", decode.bool)
    use of <- decode.field("of", decode.string)
    use team <- decode.optional_field("team", "", decode.string)
    decode.success(#(of, team, enabled))
  }
  case decode.run(body, decoder) {
    Ok(#("installation", "", enabled)) ->
      set(context, person, wiki_reach.installation, enabled)
    Ok(#("personal", "", enabled)) ->
      set(context, person, wiki_reach.personal(person.id), enabled)
    Ok(#("collection", "", enabled)) -> {
      use Nil <- collected(wiki_collection.pause(
        context.db,
        person.id,
        !enabled,
      ))
      wisp.response(204)
    }
    Ok(#("team", team, enabled)) -> {
      use team <- wiki_api.own_team(context, person, team)
      set(context, person, team, enabled)
    }
    _ -> reply.problem("invalid_body", 422)
  }
}

fn collected(
  result: Result(value, storage.Failure),
  next: fn(value) -> Response,
) -> Response {
  case result {
    Ok(value) -> next(value)
    Error(failure) -> wiki_api.refused(wiki.Failed(failure))
  }
}

fn set(
  context: Context,
  person: Person,
  scope: String,
  enabled: Bool,
) -> Response {
  case may_switch(context, person, scope) {
    Error(refusal) -> wiki_api.denied(refusal)
    Ok(Nil) ->
      case wiki.switch(context.db, scope, enabled) {
        Ok(Nil) -> wisp.response(204)
        Error(refusal) -> wiki_api.refused(refusal)
      }
  }
}

fn may_switch(
  context: Context,
  person: Person,
  scope: String,
) -> Result(Nil, rights.Refusal) {
  let store = rights.postgres(context.db)
  case scope {
    "installation" -> rights.require_administrator(store, person: person.id)
    "team/" <> _ ->
      rights.check(store, person: person.id, action: rights.Publish, scope:)
    _ -> Ok(Nil)
  }
}
