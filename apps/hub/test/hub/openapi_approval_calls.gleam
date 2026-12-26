//// The calls of the operations on approvals of named people and on their rules:
//// success and each error.

import approvals
import gleam/http.{Get, Post, Put}
import gleam/json
import gleam/option.{None}
import gleam/string
import hub/api_session_support.{type Browser}
import hub/company_people
import hub/context.{type Context}
import hub/openapi.{type Operation}
import hub/openapi_broken as broken
import hub/openapi_calls
import hub/support
import wisp.{type Request}
import wisp/simulate

pub fn approval_operation(of: Operation) -> Nil {
  use db <- support.with_database
  let #(context, admin, id) =
    api_session_support.company(support.hub(db, None), "Admin")
  use <- company_people.appointed(db, id)
  let #(_, bob, bob_id) = api_session_support.company(context, "Bob")
  case of.method, of.path {
    Get, "/api/v1/approvals" -> waiting(of, context, bob)
    Post, "/api/v1/approvals/{id}" -> answer(of, context, bob, bob_id)
    Get, "/api/v1/approval-rules" -> rules(of, context, admin, bob)
    Put, "/api/v1/approval-rules" -> write(of, context, admin, bob, bob_id)
    _, path -> panic as { "no calls test for " <> path }
  }
}

fn waiting(of: Operation, context: Context, bob: Browser) -> Nil {
  let ask = api_session_support.ask(bob, Get, of.path)
  let try = fn(context, status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  use away <- broken.database_away(context)
  let unavailable = try(away, 503, ask)
  use defect <- broken.database_defect(context)
  openapi_calls.covered(of, [
    unavailable,
    try(defect, 500, ask),
    try(context, 200, ask),
    try(context, 401, openapi_calls.without_token(ask)),
  ])
}

/// A question of a turn of the local user for one person.
fn question(context: Context, approver: String) -> #(String, String) {
  let session = support.fresh("s")
  let turn = support.claimed(context, session)
  let id = support.fresh("card")
  let assert Ok(approvals.Waiting(digest)) =
    approvals.request(
      approvals.postgres(context.db),
      mode: approvals.AlwaysAsk,
      request_id: id,
      turn_id: turn.id,
      tool: "send",
      arguments: "{}",
      approvers: [approver],
      ttl_seconds: 600,
    )
  #(id, digest)
}

fn answer(
  of: Operation,
  context: Context,
  bob: Browser,
  bob_id: String,
) -> Nil {
  let #(id, digest) = question(context, bob_id)
  let post = fn(id, fields) {
    api_session_support.ask(bob, Post, "/api/v1/approvals/" <> id)
    |> api_session_support.with_key(bob.form_key)
    |> simulate.json_body(json.object(fields))
  }
  let decision = fn(id, word, digest) {
    post(id, [
      #("decision", json.string(word)),
      #("action_digest", json.string(digest)),
    ])
  }
  let approve = decision(id, "approve", digest)
  let try = fn(context, status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  use away <- broken.database_away(context)
  let unavailable = try(away, 503, approve)
  use defect <- broken.database_defect(context)
  openapi_calls.covered(of, [
    unavailable,
    try(defect, 500, approve),
    try(context, 409, decision(id, "approve", "sha256:00")),
    try(context, 200, approve),
    try(context, 409, decision(id, "deny", digest)),
    try(context, 401, openapi_calls.without_token(approve)),
    try(context, 403, api_session_support.with_key(approve, "wrong")),
    try(context, 404, decision("none", "deny", digest)),
    try(context, 400, openapi_calls.raw(post(id, []), "{")),
    try(context, 413, decision(id, "approve", string.repeat("a", 200_000))),
    try(context, 415, simulate.string_body(approve, "approve")),
    try(context, 422, post(id, [#("decision", json.string("approve"))])),
    try(context, 422, decision(id, "maybe", digest)),
  ])
}

fn rules(of: Operation, context: Context, admin: Browser, bob: Browser) -> Nil {
  let ask = fn(who) { api_session_support.ask(who, Get, of.path) }
  let try = fn(context, status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  use away <- broken.database_away(context)
  let unavailable = try(away, 503, ask(admin))
  use defect <- broken.database_defect(context)
  openapi_calls.covered(of, [
    unavailable,
    try(defect, 500, ask(admin)),
    try(context, 200, ask(admin)),
    try(context, 401, openapi_calls.without_token(ask(admin))),
    try(context, 403, ask(bob)),
  ])
}

fn write(
  of: Operation,
  context: Context,
  admin: Browser,
  bob: Browser,
  bob_id: String,
) -> Nil {
  let tool = support.fresh("crm") <> "/drop"
  let put = fn(who: Browser, fields) -> Request {
    api_session_support.ask(who, Put, of.path)
    |> api_session_support.with_key(who.form_key)
    |> simulate.json_body(json.object(fields))
  }
  let rule = fn(who, tool, approvers) {
    put(who, [
      #("tool", json.string(tool)),
      #("approvers", json.array(approvers, json.string)),
    ])
  }
  let written = rule(admin, tool, [bob_id])
  let try = fn(context, status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  use away <- broken.database_away(context)
  let unavailable = try(away, 503, written)
  use defect <- broken.database_defect(context)
  openapi_calls.covered(of, [
    unavailable,
    try(defect, 500, written),
    try(context, 204, written),
    try(context, 401, openapi_calls.without_token(written)),
    try(context, 403, rule(bob, tool, [bob_id])),
    try(context, 400, openapi_calls.raw(put(admin, []), "{")),
    try(context, 413, rule(admin, string.repeat("a", 200_000), [bob_id])),
    try(context, 415, simulate.string_body(written, "rule")),
    try(context, 422, rule(admin, "no tool", [bob_id])),
    try(context, 422, rule(admin, tool, ["nobody"])),
    try(context, 422, put(admin, [#("tool", json.string(tool))])),
  ])
}
