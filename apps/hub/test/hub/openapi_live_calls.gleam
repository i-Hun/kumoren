//// Changing the queue and settings of a started conversation, for both agents.

import gleam/http.{Delete, Put}
import gleam/http/request as http_request
import gleam/json
import gleam/option.{None}
import gleam/string
import hub/api_session_support
import hub/openapi.{type Operation}
import hub/openapi_broken as broken
import hub/openapi_calls as calls
import hub/openapi_card_calls.{type Agent, Agent}
import hub/support
import rights
import sessions
import wisp.{type Request}
import wisp/simulate

pub fn personal(of: Operation) -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let claimed = fn() {
    let session = support.fresh("s")
    #(session, support.claimed(context, session))
  }
  let broken = broken.owner_fails(context, _)
  change(of, Agent(context, "/api/v1/sessions/", claimed, broken))
}

fn cancel(path: String, sequence: String) -> Request {
  calls.get(path <> "/messages/" <> sequence)
  |> http_request.set_method(Delete)
}

fn put(path: String, body: String) -> Request {
  calls.get(path)
  |> http_request.set_method(Put)
  |> calls.raw(body)
}

fn correct(agent: Agent, path: String, text: String) -> Nil {
  let request =
    calls.post(path <> "/messages", support.fresh("r"), [
      #("text", json.string(text)),
    ])
  let assert #(202, _) = support.send(agent.context, request)
  Nil
}

pub fn change(of: Operation, agent: Agent) -> Nil {
  let context = agent.context
  let #(name, turn) = agent.claimed()
  let path = agent.root <> name
  let try = fn(status, request) { calls.expect(context, of, status, request) }
  let #(request, missing, conflict, invalid) = case of.method, of.path {
    Delete, _ -> {
      correct(agent, path, "second")
      #(
        cancel(path, "2"),
        cancel(path, "99"),
        try(409, cancel(path, "1")),
        cancel(path, "bad"),
      )
    }
    Put, "/api/v1/sessions/{name}/queue"
    | Put, "/api/v1/teams/{team}/sessions/{name}/queue"
    -> {
      correct(agent, path, "second")
      correct(agent, path, "third")
      let queue = fn(ids) {
        put(path <> "/queue", "{\"sequences\":" <> ids <> "}")
      }
      #(
        queue("[3,2]"),
        queue("[2,99]"),
        try(409, queue("[1,2]")),
        queue("[2,2]"),
      )
    }
    Put, _ -> {
      let settings = fn(name) { put(name <> "/settings", "{\"agent\":null}") }
      let running = try(409, settings(path))
      let assert Ok(_) =
        sessions.fail_turn(
          context.turns,
          turn_id: turn.id,
          claim_number: 1,
          code: "broken",
        )
      #(
        settings(path),
        settings(agent.root <> support.fresh("s")),
        running,
        put(path <> "/settings", "{}"),
      )
    }
    _, _ -> panic as { "no calls test for " <> of.path }
  }
  let changed = try(200, request)
  assert changed.1 == "{}"
  let body_errors = case of.method {
    Put -> [
      try(400, calls.raw(request, "{")),
      try(413, calls.raw(request, string.repeat("a", 200_001))),
      try(415, simulate.string_body(request, "text")),
    ]
    _ -> []
  }
  calls.covered(of, [
    changed,
    try(200, request),
    try(401, calls.without_token(request)),
    try(403, api_session_support.without_form_key(context, request)),
    try(404, missing),
    conflict,
    try(422, invalid),
    calls.expect(agent.broken(rights.Failed("synthetic")), of, 500, request),
    calls.expect(agent.broken(rights.TryAgain), of, 503, request),
    ..body_errors
  ])
}
