//// A launcher's report names a shared sandbox, not the team of a turn.

import audit
import egress
import exception
import gleam/dict
import gleam/http.{Get, Post}
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleam/time/timestamp
import hub/action_log_support
import hub/company_people
import hub/context.{type Context}
import hub/launcher_setting
import hub/openapi.{Flag, Integer, Null, Text}
import hub/sandbox_record
import hub/support
import people
import wisp
import wisp/simulate

const company = "/api/v1/sandbox-hosts"

fn request(method: http.Method, path: String) -> wisp.Request {
  simulate.request(method, path)
  |> simulate.header("authorization", "Bearer " <> support.access_token)
}

fn review(run: fn(Context, String, String) -> Nil) -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let team = company_people.team_of(db, admin, people.local_user.id)
  company_people.lead(db, admin, team, people.local_user.id)
  let ctx = support.hub(db, None) |> support.with_sandboxes
  let assert Some(sandbox) = ctx.sandbox
  let offered = launcher_setting.Offered(["private-image"], ["small", "big"])
  let sandbox = context.Sandbox(..sandbox, offered:)
  run(context.Context(..ctx, sandbox: Some(sandbox)), admin, team)
}

fn team_path(team: String) -> String {
  "/api/v1/teams/" <> team <> "/sandbox-hosts"
}

pub fn only_admins_see_the_newest_safe_runtime_events_test() -> Nil {
  use ctx, admin, team <- review
  let denial =
    sandbox_record.denied_host("private-sandbox", "mirror.example.org")
  list.each(list.repeat(Nil, 51), fn(_) {
    assert ctx.record(denial) == Ok(Nil)
  })
  let unsafe = [
    "unknown", "head-timeout", "raw-token", "a..example", "127.0.0.1",
    "https://user:secret@x.org/path", "*.org", "a.org,b.org", "sha256:abc",
  ]
  list.each(unsafe, fn(text) {
    assert ctx.record(sandbox_record.denied_host("private-sandbox", text))
      == Ok(Nil)
  })
  let op =
    sandbox_record.admitted("private-turn", "private-owner", "command", "id")
  assert ctx.record(op) == Ok(Nil)
  let injected =
    dict.from_list([
      #("operation", audit.Code("secret")),
      #("host", audit.Code("other.example")),
    ])
  assert ctx.record(audit.Action(..op, facts: injected, outcome: audit.Denied))
    == Ok(Nil)
  assert ctx.record(audit.Action(..denial, actor: audit.Anonymous)) == Ok(Nil)
  assert support.send(ctx, request(Get, company)).0 == 404
  let assert #(200, team_body) =
    support.send(ctx, request(Get, team_path(team)))
  assert openapi.get(openapi.parse(team_body), ["runtime"]) == None
  use <- company_people.local_administrator(ctx.db, admin)
  let assert #(200, body) = support.send(ctx, request(Get, company))
  let runtime = openapi.at(openapi.parse(body), ["runtime"])
  assert openapi.at(runtime, ["launcher"]) == Flag(True)
  assert openapi.at(runtime, ["images"]) == Integer(1)
  assert openapi.at(runtime, ["sizes"]) == Integer(2)
  let assert Some([latest, admitted, ..denials]) =
    openapi.items(openapi.at(runtime, ["events"]))
  assert openapi.at(latest, ["code"]) == Text("admission_denied")
  assert openapi.at(latest, ["operation"]) == Null
  assert openapi.at(admitted, ["operation"]) == Text("command")
  let assert Text(at) = openapi.at(latest, ["at"])
  let assert Ok(_) = timestamp.parse_rfc3339(at)
  assert openapi.number(openapi.at(latest, ["id"]))
    > openapi.number(openapi.at(admitted, ["id"]))
  list.each(list.take(denials, list.length(unsafe)), fn(event) {
    assert openapi.at(event, ["code"]) == Text("network_denied")
    assert openapi.at(event, ["host"]) == Null
  })
  let assert Ok(last) = list.last(denials)
  assert openapi.at(last, ["host"]) == Text("mirror.example.org")
  list.each(
    ["private-", "secret", "other.example", "sha256:", "http://", ..unsafe],
    fn(text) {
      assert !string.contains(body, text)
    },
  )
  assert list.length(denials) == 48
}

fn allow(ctx: Context, path: String, id: Int, host: String) -> Int {
  let body =
    json.object([#("event", json.int(id)), #("host", json.string(host))])
  let response =
    request(Post, path) |> simulate.json_body(body) |> support.send(ctx, _)
  response.0
}

pub fn an_administrator_can_append_without_team_membership_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let member = company_people.someone(db, "Member")
  let team = company_people.team_of(db, admin, member.id)
  let scope = "team/" <> team
  let ctx = support.hub(db, None)
  let host = "mirror.example.org"
  let mark = action_log_support.mark(db)
  assert ctx.record(sandbox_record.denied_host("shared", host)) == Ok(Nil)
  let assert [report] = action_log_support.after(db, mark)
  assert egress.set(db, scope, Some(["old.org"])) == Ok(Nil)
  assert allow(ctx, team_path(team), report.id, host) == 404
  use <- company_people.local_administrator(db, admin)
  assert allow(ctx, team_path(team), report.id, host) == 204
  assert egress.find(db, scope) == Ok(Some(["old.org", host]))
}

pub fn an_exact_refusal_can_extend_only_an_explicit_authorized_list_test() -> Nil {
  use ctx, admin, team <- review
  let host = "mirror.example.org"
  let scope = "team/" <> team
  let path = team_path(team)
  let mark = action_log_support.mark(ctx.db)
  assert ctx.record(sandbox_record.denied_host("shared", host)) == Ok(Nil)
  let assert [report] = action_log_support.after(ctx.db, mark)
  use <- exception.defer(fn() {
    assert egress.set(ctx.db, egress.company, None) == Ok(Nil)
  })
  assert egress.set(ctx.db, egress.company, Some(["base.org"])) == Ok(Nil)
  assert allow(ctx, path, report.id, host) == 404
  assert allow(ctx, company, report.id, host) == 404
  use <- company_people.local_administrator(ctx.db, admin)
  assert allow(ctx, path, report.id, host) == 409
  assert egress.find(ctx.db, scope) == Ok(None)
  assert egress.set(ctx.db, scope, Some(["old.org"])) == Ok(Nil)
  assert allow(ctx, path, report.id, "other.org") == 409
  assert allow(ctx, path, report.id + 1, host) == 409
  assert allow(ctx, path, report.id, "*.org") == 422
  assert allow(ctx, path, report.id, host) == 204
  assert egress.allowed(ctx.db, team: Some(scope), agents: [])
    == Ok(Some(["old.org", host]))
  assert egress.allowed(ctx.db, team: Some(scope), agents: [Some(["old.org"])])
    == Ok(Some(["old.org"]))
  assert egress.find(ctx.db, egress.company) == Ok(Some(["base.org"]))
  let changes =
    action_log_support.after(ctx.db, mark)
    |> action_log_support.named("sandbox.hosts.changed")
  let assert [team_denied, company_denied, saved] = changes
  assert team_denied.action.outcome == audit.Denied
  assert company_denied.action.outcome == audit.Denied
  assert saved.action.actor == audit.Person(people.local_user.id)
  assert saved.action.target == scope
  assert saved.action.outcome == audit.Done
  assert dict.get(saved.action.facts, "host.1") == Ok(audit.Code(host))
  assert dict.get(saved.action.facts, "event") == Ok(audit.Number(report.id))
  assert allow(ctx, company, report.id, host) == 204
  assert egress.find(ctx.db, egress.company) == Ok(Some(["base.org", host]))
}
