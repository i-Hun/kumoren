//// The calls of the operations on triggers: success and each error.

import gleam/http.{type Method, Delete, Get, Post, Put}
import gleam/json.{type Json}
import gleam/list
import gleam/option.{None, Some}
import hub/context.{type Context, Context}
import hub/openapi.{type Operation}
import hub/openapi_calls
import hub/openapi_key_calls
import hub/support
import triggers
import wisp.{type Request}
import wisp/simulate

pub fn trigger_operation(of: Operation) -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  case of.method, of.path {
    Get, "/api/v1/triggers" -> index(of, context)
    Post, "/api/v1/triggers" -> create(of, context)
    Delete, "/api/v1/triggers/{id}" -> remove(of, context)
    Put, "/api/v1/triggers/{id}/paused" -> pause(of, context)
    Get, "/api/v1/triggers/{id}/runs" -> runs(of, context)
    _, path -> panic as { "no calls test for " <> path }
  }
}

fn call(method: Method, path: String) -> Request {
  simulate.request(method, "/api/v1/triggers" <> path)
  |> simulate.header("authorization", "Bearer " <> support.access_token)
}

fn ask(
  context: Context,
  of: Operation,
  status: Int,
  request: Request,
) -> #(Int, String) {
  openapi_calls.expect(context, of, status, request)
}

fn body(fields: List(#(String, Json))) -> Json {
  json.object([
    #("name", json.string("Report")),
    #("prompt", json.string("Which orders are late?")),
    ..fields
  ])
}

fn daily() -> Json {
  body([
    #("cron", json.string("@daily")),
    #("zone", json.string("Europe/Berlin")),
  ])
}

fn made(context: Context) -> String {
  let request = simulate.json_body(call(Post, ""), daily())
  let assert #(200, answer) = support.send(context, request)
  support.text_of(answer, "id")
}

fn index(of: Operation, context: Context) -> Nil {
  let request = call(Get, "")
  let _ = made(context)
  let _ =
    triggers.create(
      context.db,
      person_id: "local",
      draft: triggers.draft(
        None,
        "Alarm",
        "Look",
        None,
        triggers.event(triggers.standard, None),
        None,
        triggers.kept,
      ),
      now: 0,
    )
  openapi_calls.covered(of, [
    ask(context, of, 200, request),
    ..openapi_key_calls.failures(of, context, request)
  ])
}

fn create(of: Operation, context: Context) -> Nil {
  let request = simulate.json_body(call(Post, ""), daily())
  let with = fn(context, status, fields) {
    ask(context, of, status, simulate.json_body(call(Post, ""), body(fields)))
  }
  let missing = #("team", json.string("nobody"))
  let unknown = #("conversation", json.string(support.fresh("c")))
  let at = #("at", json.string("2030-01-01T09:00:00Z"))
  let refused = fn(fields) { with(context, 422, fields) }
  let events = fn(check, header) {
    #(
      "event",
      json.object([
        #("check", json.string(check)),
        #("header", json.string(header)),
      ]),
    )
  }
  let taking =
    Context(
      ..context,
      event_secret: Some("a secret of the installation, long enough"),
    )
  list.repeat(Nil, triggers.per_person)
  |> list.each(fn(_) {
    let _ = triggers.remove(context.db, person_id: "local", id: made(context))
  })
  openapi_calls.covered(
    of,
    list.flatten([
      [
        ask(context, of, 200, request),
        with(context, 200, [at]),
        with(context, 404, [at, missing]),
        with(context, 404, [at, unknown]),
        with(context, 409, [at, #("script", json.string("df -h"))]),
        with(support.with_sandboxes(context), 200, [
          at,
          #("script", json.string("df -h")),
        ]),
        with(support.with_sandboxes(context), 422, [
          at,
          #("script", json.string(" ")),
        ]),
        refused([#("at", json.string("tomorrow"))]),
        refused([#("at", json.string("2020-01-01T09:00:00Z"))]),
        refused([
          #("cron", json.string("often")),
          #("zone", json.string("UTC")),
        ]),
        refused([#("cron", json.string("@daily"))]),
        with(taking, 200, [events("signed", "x-signature")]),
        with(taking, 422, [events("token", "X Token")]),
        with(taking, 422, [events("md5", "x-token")]),
        with(taking, 422, [events("standard", ""), at]),
        with(Context(..context, event_secret: None), 409, [
          events("standard", ""),
        ]),
      ],
      openapi_key_calls.bad_bodies(of, context, request),
      openapi_key_calls.failures(of, context, request),
      [too_many(of, context, request)],
    ]),
  )
}

/// A person at the limit gets no more.
fn too_many(
  of: Operation,
  context: Context,
  request: Request,
) -> #(Int, String) {
  list.repeat(Nil, triggers.per_person)
  |> list.each(fn(_) {
    let _ = support.send(context, request)
  })
  let answer = ask(context, of, 409, request)
  let assert Ok(all) = triggers.of_person(context.db, "local")
  list.each(all, fn(trigger) {
    let _ = triggers.remove(context.db, person_id: "local", id: trigger.id)
  })
  answer
}

fn remove(of: Operation, context: Context) -> Nil {
  let request = call(Delete, "/" <> made(context))
  openapi_calls.covered(of, [
    ask(context, of, 204, request),
    ask(context, of, 404, call(Delete, "/nothing")),
    ..openapi_key_calls.failures(of, context, request)
  ])
}

fn pause(of: Operation, context: Context) -> Nil {
  let id = made(context)
  let put = fn(path, paused) {
    simulate.json_body(
      call(Put, path),
      json.object([#("paused", json.bool(paused))]),
    )
  }
  let request = put("/" <> id <> "/paused", True)
  openapi_calls.covered(of, [
    ask(context, of, 204, request),
    ask(context, of, 204, put("/" <> id <> "/paused", False)),
    ask(context, of, 404, put("/nothing/paused", True)),
    ask(context, of, 404, put("/nothing/paused", False)),
    ..list.append(
      openapi_key_calls.bad_bodies(of, context, request),
      openapi_key_calls.failures(of, context, request),
    )
  ])
  let _ = triggers.remove(context.db, person_id: "local", id:)
  Nil
}

fn runs(of: Operation, context: Context) -> Nil {
  let request = call(Get, "/" <> made(context) <> "/runs")
  openapi_calls.covered(of, [
    ask(context, of, 200, request),
    ask(context, of, 404, call(Get, "/nothing/runs")),
    ..openapi_key_calls.failures(of, context, request)
  ])
}
