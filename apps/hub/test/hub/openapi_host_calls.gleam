//// The calls of the operations on the lists of hosts: success and each error.

import egress
import exception
import gleam/http.{Delete, Get, Post, Put}
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/action_log_support
import hub/api_session_support
import hub/company_people
import hub/context.{type Context}
import hub/openapi.{type Operation}
import hub/openapi_broken as broken
import hub/openapi_calls
import hub/sandbox_record
import hub/support
import people
import wisp.{type Request}
import wisp/simulate

pub fn host_operation(of: Operation) -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let context = support.hub(db, None)
  let team = company_people.team_of(db, admin, people.local_user.id)
  company_people.lead(db, admin, team, people.local_user.id)
  let path = string.replace(of.path, "{team}", team)
  let request =
    simulate.request(of.method, path)
    |> simulate.header("authorization", "Bearer " <> support.access_token)
  case of.method {
    Get -> read(of, context, admin, request)
    Post -> allow(of, context, admin, request, team)
    Put -> put(of, context, admin, request)
    Delete -> reset(of, context, admin, request)
    _ -> panic as "no calls test for this method"
  }
}

fn expect(
  context: Context,
  of: Operation,
  status: Int,
  request: Request,
) -> #(Int, String) {
  openapi_calls.expect(context, of, status, request)
}

/// The answers to a request that meets no database and one without its tables.
fn broken_database(
  context: Context,
  of: Operation,
  request: Request,
) -> List(#(Int, String)) {
  use away <- broken.database_away(context)
  let unavailable = expect(away, of, 503, request)
  use defect <- broken.database_defect(context)
  [unavailable, expect(defect, of, 500, request)]
}

fn read(
  of: Operation,
  context: Context,
  admin: String,
  request: Request,
) -> Nil {
  let common = [
    expect(context, of, 401, openapi_calls.without_token(request)),
    ..broken_database(context, of, request)
  ]
  let unknown = string.replace(of.path, "{team}", "no-such-team")
  let hidden = case of.path {
    // Only an administrator sees the company list.
    "/api/v1/sandbox-hosts" -> expect(context, of, 404, request)
    _ -> expect(context, of, 404, openapi_calls.get(unknown))
  }
  company_people.local_administrator(context.db, admin, fn() {
    openapi_calls.covered(of, [
      hidden,
      expect(context, of, 200, request),
      ..common
    ])
  })
}

fn put(
  of: Operation,
  context: Context,
  admin: String,
  request: Request,
) -> Nil {
  use <- restored(context)
  let hosts = fn(names) {
    simulate.json_body(
      request,
      json.object([#("hosts", json.array(names, json.string))]),
    )
  }
  let good = hosts(["pypi.org"])
  let common = [
    expect(context, of, 404, good),
    expect(context, of, 400, openapi_calls.raw(good, "{")),
    expect(context, of, 401, openapi_calls.without_token(good)),
    expect(
      context,
      of,
      403,
      api_session_support.without_form_key(context, good),
    ),
    expect(
      context,
      of,
      413,
      openapi_calls.raw(good, string.repeat(" ", 200_001)),
    ),
    expect(context, of, 415, simulate.string_body(good, "Hello")),
    expect(context, of, 422, simulate.json_body(request, json.object([]))),
    expect(context, of, 422, hosts(["*.org"])),
    ..broken_database(context, of, good)
  ]
  company_people.local_administrator(context.db, admin, fn() {
    openapi_calls.covered(
      of,
      list.append(common, [expect(context, of, 204, good)]),
    )
  })
}

fn allow(
  of: Operation,
  context: Context,
  admin: String,
  request: Request,
  team: String,
) -> Nil {
  use <- restored(context)
  let scope = case of.path {
    "/api/v1/sandbox-hosts" -> egress.company
    _ -> "team/" <> team
  }
  let host = "mirror.example.org"
  let mark = action_log_support.mark(context.db)
  assert context.record(sandbox_record.denied_host("shared", host)) == Ok(Nil)
  let assert [entry] = action_log_support.after(context.db, mark)
  let body =
    json.object([#("event", json.int(entry.id)), #("host", json.string(host))])
  let good = simulate.json_body(request, body)
  let common = [
    expect(context, of, 404, good),
    expect(context, of, 400, openapi_calls.raw(good, "{")),
    expect(context, of, 401, openapi_calls.without_token(good)),
    expect(
      context,
      of,
      403,
      api_session_support.without_form_key(context, good),
    ),
    expect(
      context,
      of,
      413,
      openapi_calls.raw(good, string.repeat(" ", 200_001)),
    ),
    expect(context, of, 415, simulate.string_body(good, "Hello")),
    expect(context, of, 422, simulate.json_body(request, json.object([]))),
    ..broken_database(context, of, good)
  ]
  use <- company_people.local_administrator(context.db, admin)
  let inherited = expect(context, of, 409, good)
  assert egress.set(context.db, scope, Some([])) == Ok(Nil)
  openapi_calls.covered(of, [
    expect(context, of, 204, good),
    inherited,
    ..common
  ])
}

fn reset(
  of: Operation,
  context: Context,
  admin: String,
  request: Request,
) -> Nil {
  let common = [
    expect(context, of, 404, request),
    expect(context, of, 401, openapi_calls.without_token(request)),
    expect(
      context,
      of,
      403,
      api_session_support.without_form_key(context, request),
    ),
    ..broken_database(context, of, request)
  ]
  company_people.local_administrator(context.db, admin, fn() {
    openapi_calls.covered(of, [expect(context, of, 204, request), ..common])
  })
}

/// Other tests read the list of the company.
fn restored(context: Context, run: fn() -> Nil) -> Nil {
  use <- exception.defer(fn() {
    assert egress.set(context.db, egress.company, None) == Ok(Nil)
  })
  run()
}
