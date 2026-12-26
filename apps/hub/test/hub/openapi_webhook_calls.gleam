//// The calls of the operations on the notifications of a key and of a person:
//// success and each error.

import gleam/http.{Delete, Get, Put}
import gleam/http/request
import gleam/json
import gleam/list
import gleam/option.{None}
import gleam/string
import hub/context.{type Context, Context}
import hub/key_support
import hub/openapi.{type Operation}
import hub/openapi_calls
import hub/openapi_key_calls
import hub/support
import hub/webhook_support
import people
import webhooks
import wisp/simulate

pub fn webhook_operation(of: Operation) -> Nil {
  use db <- support.with_database
  let context = webhook_support.hub(db, "hooks.example.com")
  case of.path {
    "/api/v1/notifications" -> own(of, context)
    _ -> of_a_key(of, context)
  }
}

/// The token is the local user: their address is switched off at the end, or
/// the turns of other tests would be told there.
fn own(of: Operation, context: Context) -> Nil {
  let call = fn(method) {
    simulate.request(method, "/api/v1/notifications")
    |> simulate.header("authorization", "Bearer " <> support.access_token)
  }
  let set = fn(url) {
    call(Put) |> simulate.json_body(json.object([#("url", json.string(url))]))
  }
  let ask = fn(context, status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  let url = webhook_support.url
  let read = call(Get)
  let after = fn(value) { request.set_query(read, [#("after", value)]) }
  let off = Context(..context, webhooks: None)
  let answers = case of.method {
    Get -> [
      ask(context, 200, read),
      ask(context, 422, after("-1")),
      ..openapi_key_calls.failures(of, context, read)
    ]
    Put ->
      list.flatten([
        [
          ask(context, 200, set(url)),
          ask(context, 422, set("hooks.example.com")),
          ask(context, 422, set("https://other.example.com/")),
          ask(off, 409, set(url)),
        ],
        openapi_key_calls.bad_bodies(of, context, set(url)),
        openapi_key_calls.failures(of, context, set(url)),
      ])
    Delete -> [
      ask(context, 204, call(Delete)),
      ..openapi_key_calls.failures(of, context, call(Delete))
    ]
    _ -> panic as "no calls test for a method of notifications"
  }
  openapi_calls.covered(of, answers)
  let assert #(204, _) = support.send(context, call(Delete))
  Nil
}

fn of_a_key(of: Operation, context: Context) -> Nil {
  let key = key_support.key(context, people.local_user.id).id
  case of.method {
    Get -> read(of, context, key)
    Put -> turn_on(of, context, key)
    Delete -> turn_off(of, context, key)
    _ -> panic as "no calls test for a method of notifications"
  }
}

fn read(of: Operation, context: Context, key_id: String) -> Nil {
  let ask = fn(status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  let plain = webhook_support.read(key_id)
  let quiet = ask(200, plain)
  assert string.contains(quiet.1, "\"url\":null")
  let url = webhook_support.url
  let assert #(200, _) =
    support.send(context, webhook_support.turn_on(key_id, url))
  let assert Ok(Nil) =
    webhooks.add(
      context.db,
      owner: key_id,
      turn_id: "t1",
      conversation: "orders",
      team: None,
      state: webhooks.Done,
    )
  let shown = ask(200, plain)
  assert string.contains(shown.1, "\"url\":\"" <> url <> "\"")
  assert string.contains(shown.1, "\"type\":\"turn.done\"")
  assert string.contains(shown.1, "\"delivery\":\"pending\"")
  let after = fn(value) { request.set_query(plain, [#("after", value)]) }
  openapi_calls.covered(of, [
    quiet,
    shown,
    ask(200, after("1")),
    ask(422, after("-1")),
    ask(422, after("one")),
    ask(422, after("9223372036854775808")),
    ask(404, webhook_support.read("unknown")),
    ..openapi_key_calls.failures(of, context, plain)
  ])
}

fn turn_on(of: Operation, context: Context, key_id: String) -> Nil {
  let set = fn(context, status, url) {
    let request = webhook_support.turn_on(key_id, url)
    openapi_calls.expect(context, of, status, request)
  }
  let url = webhook_support.url
  let first = set(context, 200, url)
  let again = set(context, 200, url)
  assert support.text_of(first.1, "secret")
    != support.text_of(again.1, "secret")
  let unknown = webhook_support.turn_on("unknown", url)
  let answers = [
    first,
    again,
    set(context, 422, "hooks.example.com"),
    set(context, 422, "https://other.example.com/"),
    set(Context(..context, webhooks: None), 409, url),
    openapi_calls.expect(context, of, 404, unknown),
  ]
  let request = webhook_support.turn_on(key_id, url)
  openapi_calls.covered(
    of,
    list.flatten([
      answers,
      openapi_key_calls.bad_bodies(of, context, request),
      openapi_key_calls.failures(of, context, request),
    ]),
  )
}

fn turn_off(of: Operation, context: Context, key_id: String) -> Nil {
  let ask = fn(status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  let request = webhook_support.turn_off(key_id)
  let failed = openapi_key_calls.failures(of, context, request)
  openapi_calls.covered(of, [
    ask(204, request),
    ask(204, request),
    ask(404, webhook_support.turn_off("unknown")),
    ..failed
  ])
}
