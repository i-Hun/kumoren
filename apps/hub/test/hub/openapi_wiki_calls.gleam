//// The calls of the operations on the wiki: success and each error.

import exception
import gleam/dynamic/decode
import gleam/http.{type Method, Delete, Get, Post, Put}
import gleam/json.{type Json}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/api_session_support
import hub/company_people
import hub/context.{type Context}
import hub/openapi.{type Operation}
import hub/openapi_broken as broken
import hub/openapi_calls
import hub/support
import people
import rights
import wiki
import wisp.{type Request}
import wisp/simulate

/// The local user is a plain member of `team`, so no administrator of the
/// installation and no lead. `page` is their own page, `shared` one of the team.
type Pages {
  Pages(context: Context, team: String, page: String, shared: String)
}

pub fn wiki_operation(of: Operation) -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let context = support.hub(db, None)
  let local = people.local_user.id
  let team = company_people.team_of(db, admin, local)
  let scopes = ["installation", "personal/" <> local, "team/" <> team]
  let set = fn(enabled) {
    list.each(scopes, fn(scope) {
      let assert Ok(Nil) = wiki.switch(db, scope, enabled)
    })
  }
  set(True)
  use <- exception.defer(fn() { set(False) })
  let page = made(context, None)
  let shared = made(context, Some(team))
  let pages = Pages(context, team, page, shared)
  case of.method, of.path {
    Get, "/api/v1/wiki/settings" -> settings(of, pages)
    Put, "/api/v1/wiki/settings" -> switch(of, pages)
    Get, "/api/v1/wiki/pages" -> index(of, pages)
    Post, "/api/v1/wiki/pages" -> create(of, pages)
    Get, "/api/v1/wiki/pages/{id}" -> read(of, pages)
    Put, "/api/v1/wiki/pages/{id}" -> write(of, pages)
    Delete, "/api/v1/wiki/pages/{id}" -> delete(of, pages)
    _, path -> panic as { "no calls test for " <> path }
  }
}

fn call(method: Method, path: String) -> Request {
  simulate.request(method, "/api/v1/wiki/" <> path)
  |> simulate.header("authorization", "Bearer " <> support.access_token)
}

fn body(request: Request, fields: List(#(String, Json))) -> Request {
  simulate.json_body(request, json.object(fields))
}

fn new_page(team: option.Option(String), title: String) -> Request {
  let of_team = case team {
    Some(team) -> [#("team", json.string(team))]
    None -> []
  }
  let statement =
    json.object([
      #("text", json.string("Ships on Friday.")),
      #("source", json.string("memory:1")),
    ])
  call(Post, "pages")
  |> body([
    #("kind", json.string("project")),
    #("title", json.string(title)),
    #("statements", json.preprocessed_array([statement])),
    ..of_team
  ])
}

fn made(context: Context, team: option.Option(String)) -> String {
  let assert #(201, answer) =
    support.send(context, new_page(team, support.fresh("page")))
  support.text_of(answer, "id")
}

fn ask(
  pages: Pages,
  of: Operation,
  status: Int,
  request: Request,
) -> #(Int, String) {
  openapi_calls.expect(pages.context, of, status, request)
}

/// No token, a database that is away and one without tables.
fn failures(
  of: Operation,
  pages: Pages,
  request: Request,
) -> List(#(Int, String)) {
  let away = {
    use context <- broken.database_away(pages.context)
    openapi_calls.expect(context, of, 503, request)
  }
  let defect = {
    use context <- broken.database_defect(pages.context)
    openapi_calls.expect(context, of, 500, request)
  }
  [ask(pages, of, 401, openapi_calls.without_token(request)), away, defect]
}

/// The same for an operation that changes something: a browser also needs the
/// form key.
fn changing(
  of: Operation,
  pages: Pages,
  request: Request,
) -> List(#(Int, String)) {
  let without_key = api_session_support.without_form_key(pages.context, request)
  [ask(pages, of, 403, without_key), ..failures(of, pages, request)]
}

fn bad_bodies(
  of: Operation,
  pages: Pages,
  request: Request,
) -> List(#(Int, String)) {
  let large = [#("title", json.string(string.repeat("a", 9_000_000)))]
  [
    ask(pages, of, 400, openapi_calls.raw(request, "{")),
    ask(pages, of, 413, body(request, large)),
    ask(pages, of, 415, simulate.string_body(request, "Hello")),
    ask(pages, of, 422, body(request, [])),
  ]
}

fn settings(of: Operation, pages: Pages) -> Nil {
  let request = call(Get, "settings")
  let shown = ask(pages, of, 200, request)
  assert string.contains(shown.1, pages.team)
  openapi_calls.covered(of, [shown, ..failures(of, pages, request)])
}

/// Stopping automatic updates does not hide pages or change anyone else's setting.
fn collection(of: Operation, pages: Pages) -> Nil {
  let context = pages.context
  let #(company, browser, _) = api_session_support.company(context, "Reader")
  let paused = fn(context, request) {
    let assert #(200, settings) = support.send(context, request)
    let assert Ok(value) =
      json.parse(settings, decode.at(["collection", "paused"], decode.bool))
    value
  }
  let mine = call(Get, "settings")
  let theirs = api_session_support.ask(browser, Get, "/api/v1/wiki/settings")
  let change = fn(enabled) {
    call(Put, "settings")
    |> body([
      #("of", json.string("collection")),
      #("enabled", json.bool(enabled)),
    ])
  }
  let _ = ask(pages, of, 204, change(False))
  assert paused(context, mine)
  assert !paused(company, theirs)
  let assert #(200, visible) = support.send(context, call(Get, "pages"))
  assert string.contains(visible, pages.page)
  let _ = ask(pages, of, 204, change(True))
  assert !paused(context, mine)
}

fn switch(of: Operation, pages: Pages) -> Nil {
  let request = fn(fields) { call(Put, "settings") |> body(fields) }
  let on = #("enabled", json.bool(True))
  let own = request([#("of", json.string("personal")), on])
  let done = ask(pages, of, 204, own)
  collection(of, pages)
  // A member is not the lead of the team.
  let team = fn(name) {
    request([#("of", json.string("team")), #("team", json.string(name)), on])
  }
  openapi_calls.covered(
    of,
    list.flatten([
      [
        done,
        ask(
          pages,
          of,
          422,
          request([
            #("of", json.string("collection")),
            #("team", json.string(pages.team)),
            on,
          ]),
        ),
        ask(pages, of, 403, team(pages.team)),
        ask(pages, of, 404, team(support.fresh("t"))),
      ],
      bad_bodies(of, pages, own),
      changing(of, pages, own),
    ]),
  )
}

fn index(of: Operation, pages: Pages) -> Nil {
  let request = call(Get, "pages")
  let shown = ask(pages, of, 200, request)
  assert string.contains(shown.1, pages.page)
  openapi_calls.covered(of, [
    shown,
    ask(pages, of, 404, call(Get, "pages?team=" <> support.fresh("t"))),
    ask(pages, of, 422, call(Get, "pages?q=" <> string.repeat("a", 1001))),
    ..failures(of, pages, request)
  ])
}

fn create(of: Operation, pages: Pages) -> Nil {
  let title = support.fresh("new")
  let request = new_page(None, title)
  let done = ask(pages, of, 201, request)
  openapi_calls.covered(
    of,
    list.flatten([
      [
        done,
        ask(pages, of, 409, request),
        ask(pages, of, 404, new_page(Some(support.fresh("t")), title)),
      ],
      bad_bodies(of, pages, request),
      changing(of, pages, request),
    ]),
  )
}

fn read(of: Operation, pages: Pages) -> Nil {
  let request = call(Get, "pages/" <> pages.shared)
  let shown = ask(pages, of, 200, request)
  assert string.contains(shown.1, "\"may_delete\":false")
  openapi_calls.covered(of, [
    shown,
    ask(pages, of, 404, call(Get, "pages/" <> support.fresh("wiki"))),
    ..failures(of, pages, request)
  ])
}

fn write(of: Operation, pages: Pages) -> Nil {
  let change = fn(id) {
    call(Put, "pages/" <> id)
    |> body([
      #("seen", json.int(1)),
      #("title", json.string("Changed")),
      #("statements", json.preprocessed_array([])),
    ])
  }
  let request = change(pages.page)
  let done = ask(pages, of, 204, request)
  openapi_calls.covered(
    of,
    list.flatten([
      [
        done,
        ask(pages, of, 409, request),
        ask(pages, of, 404, change(support.fresh("wiki"))),
      ],
      bad_bodies(of, pages, request),
      changing(of, pages, request),
    ]),
  )
}

fn delete(of: Operation, pages: Pages) -> Nil {
  let request = call(Delete, "pages/" <> pages.page)
  let failed = failures(of, pages, request)
  // A member may not delete a page of the team.
  let forbidden = ask(pages, of, 403, call(Delete, "pages/" <> pages.shared))
  let assert Ok(Nil) =
    rights.check(
      rights.postgres(pages.context.db),
      person: people.local_user.id,
      action: rights.Write,
      scope: "team/" <> pages.team,
    )
  let done = ask(pages, of, 204, request)
  let gone = ask(pages, of, 404, request)
  openapi_calls.covered(of, [done, gone, forbidden, ..failed])
}
