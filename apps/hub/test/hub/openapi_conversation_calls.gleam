//// The calls of the list of conversations, of a title and of a removal:
//// success and each error, for both agents.

import gleam/http.{Delete, Put}
import gleam/http/request as http_request
import gleam/json
import gleam/list
import gleam/option.{None}
import gleam/string
import hub/api_session_support
import hub/context.{type Context}
import hub/openapi.{type Operation}
import hub/openapi_broken as broken
import hub/openapi_calls
import hub/support
import rights
import sessions
import storage
import wisp.{type Request}
import wisp/simulate

/// Where the conversations of one agent are.
pub type Agent {
  Agent(
    context: Context,
    /// The path before the name of a conversation of the person.
    root: String,
    /// The path of a conversation that the person may not use.
    foreign: String,
    /// Starts a conversation of this name.
    start: fn(String) -> Nil,
  )
}

/// The local user and their personal agent.
pub fn personal(of: Operation, foreign: fn(Context) -> String) -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let root = "/api/v1/sessions/"
  let start = fn(name) {
    let assert Ok(_) =
      sessions.accept_message(
        sessions.postgres(db),
        session_id: name,
        request_key: "r-1",
        text: "Hello",
        sandbox_name: "local",
      )
    Nil
  }
  case of.path {
    "/api/v1/sessions" -> list_conversations(of, context, start)
    "/api/v1/session-search" -> search(of, context)
    _ -> change(of, Agent(context, root, root <> foreign(context), start))
  }
}

pub fn change(of: Operation, agent: Agent) -> Nil {
  case of.method {
    Put -> rename(of, agent)
    Delete -> remove(of, agent)
    _ -> panic as { "no calls test for " <> of.path }
  }
}

fn list_conversations(
  of: Operation,
  context: Context,
  start: fn(String) -> Nil,
) -> Nil {
  let names = list.map(list.repeat(Nil, 51), fn(_) { support.fresh("s") })
  list.each(names, start)
  let try = fn(context, status, query) {
    let request = openapi_calls.get("/api/v1/sessions" <> query)
    openapi_calls.expect(context, of, status, request)
  }
  let first = try(context, 200, "")
  let next = support.text_of(first.1, "next_cursor")
  let second = try(context, 200, "?cursor=" <> next)
  let assert Ok(oldest) = list.first(names)
  assert !string.contains(first.1, "\"" <> oldest <> "\"")
  assert string.contains(second.1, "\"" <> oldest <> "\"")
  let request = openapi_calls.get("/api/v1/sessions")
  let refused = openapi_calls.without_token(request)
  let without_scopes = fn(refusal) {
    let conversations =
      context.Conversations(..context.conversations, scopes: fn(_) {
        Error(refusal)
      })
    context.Context(..context, conversations:)
  }
  openapi_calls.covered(of, [
    first,
    second,
    openapi_calls.expect(context, of, 401, refused),
    try(context, 422, "?cursor=wrong"),
    try(without_scopes(rights.Failed("synthetic")), 500, ""),
    try(without_scopes(rights.TryAgain), 503, ""),
    try(broken.owners_fail(context, storage.Defect("synthetic")), 500, ""),
    try(broken.owners_fail(context, storage.Unavailable), 503, ""),
  ])
}

fn search(of: Operation, context: Context) -> Nil {
  let ask = fn(query) {
    openapi_calls.post(of.path, "search", [#("query", json.string(query))])
  }
  let request = ask(support.fresh("needle"))
  let try = fn(status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  let failed = broken.owners_fail(context, storage.Unavailable)
  openapi_calls.covered(of, [
    try(200, request),
    try(400, openapi_calls.raw(request, "{")),
    try(401, openapi_calls.without_token(request)),
    try(403, api_session_support.without_form_key(context, request)),
    try(413, ask(string.repeat("x", 200_000))),
    try(415, simulate.string_body(request, "search")),
    try(422, ask(" ")),
    openapi_calls.expect(failed, of, 503, request),
  ])
}

fn put(path: String, title: json.Json) -> Request {
  openapi_calls.get(path <> "/title")
  |> http_request.set_method(Put)
  |> simulate.json_body(json.object([#("title", title)]))
}

fn rename(of: Operation, agent: Agent) -> Nil {
  let Agent(context:, root:, foreign:, start:) = agent
  let name = support.fresh("s")
  start(name)
  let try = fn(context, status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  let request = put(root <> name, json.string(" Plan "))
  let renamed = try(context, 200, request)
  assert renamed.1 == "{\"title\":\"Plan\"}"
  let long = string.repeat("a", 200_000)
  openapi_calls.covered(of, [
    renamed,
    try(context, 200, request),
    try(context, 400, openapi_calls.raw(request, "{")),
    try(context, 401, openapi_calls.without_token(request)),
    try(context, 403, api_session_support.without_form_key(context, request)),
    try(context, 404, put(foreign, json.string("Plan"))),
    try(context, 404, put(root <> support.fresh("s"), json.string("Plan"))),
    try(context, 413, put(root <> name, json.string(long))),
    try(context, 415, simulate.string_body(request, "Plan")),
    try(context, 422, put(root <> "a.b", json.string("Plan"))),
    try(context, 422, put(root <> name, json.int(1))),
    try(context, 422, put(root <> name, json.string(" "))),
    try(broken.change_fails(context, storage.Defect("s")), 500, request),
    try(broken.change_fails(context, storage.Unavailable), 503, request),
  ])
}

fn remove(of: Operation, agent: Agent) -> Nil {
  let Agent(context:, root:, foreign:, start:) = agent
  let name = support.fresh("s")
  start(name)
  let request = fn(path) {
    http_request.set_method(openapi_calls.get(path), Delete)
  }
  let try = fn(context, status, path) {
    openapi_calls.expect(context, of, status, request(path))
  }
  let refused = openapi_calls.without_token(request(root <> name))
  let without_key =
    api_session_support.without_form_key(context, request(root <> name))
  let removed = try(context, 204, root <> name)
  // It still opens by its name.
  let read = openapi_calls.get(root <> name)
  assert support.send(context, read).0 == 200
  openapi_calls.covered(of, [
    removed,
    try(context, 204, root <> name),
    openapi_calls.expect(context, of, 401, refused),
    openapi_calls.expect(context, of, 403, without_key),
    try(context, 404, foreign),
    try(context, 404, root <> support.fresh("s")),
    try(context, 422, root <> "a.b"),
    try(broken.change_fails(context, storage.Defect("s")), 500, root <> name),
    try(broken.change_fails(context, storage.Unavailable), 503, root <> name),
  ])
}
