//// Which hosts an operation of a sandbox may reach, from the lists in the public
//// API to the answer that the launcher gets (ADR-0083).

import audit
import egress
import exception
import gleam/bit_array
import gleam/crypto
import gleam/dict
import gleam/http.{type Method, Delete, Get, Post, Put}
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import hub/action_log_support
import hub/agent_support
import hub/company_people
import hub/config
import hub/context.{type Context, Context, Conversations}
import hub/launcher_setting
import hub/openapi
import hub/skills
import hub/support.{type Turn}
import identity
import people
import registry
import rights
import skill_hub
import wisp.{type Request}
import wisp/simulate

const launcher = "launcher-0123456789abcdef0123456789abcdef"

fn personal(run: fn(Context, String) -> Nil) -> Nil {
  use db <- support.with_database
  let config =
    config.Config(
      ..support.configuration(),
      launcher: Some(launcher_setting.Launcher(
        "http://launcher",
        launcher,
        launcher_setting.nothing(),
      )),
    )
  let ctx = context.build(db, config, None)
  support.drain(ctx)
  let name = support.fresh("sandbox")
  // The list of the company is shared by every test.
  use <- exception.defer(fn() {
    assert egress.set(db, egress.company, None) == Ok(Nil)
  })
  run(support.in_sandbox(ctx, name), name)
}

fn send(
  ctx: Context,
  bearer: String,
  path: String,
  fields: List(#(String, String)),
) -> #(Int, String) {
  let fields = list.map(fields, fn(field) { #(field.0, json.string(field.1)) })
  simulate.request(Post, "/internal/v1/sandbox-operations/" <> path)
  |> simulate.header("authorization", "Bearer " <> bearer)
  |> simulate.json_body(json.object(fields))
  |> support.send(ctx, _)
}

/// The answer to one command of the turn. It is finished at once.
fn command(ctx: Context, turn: Turn, name: String) -> #(Int, String) {
  let id = crypto.strong_random_bytes(16) |> bit_array.base16_encode
  let answer =
    send(ctx, launcher, "admit", [
      #("operation_id", id),
      #("turn_id", turn.id),
      #("token", turn.token),
      #("sandbox", name),
      #("action", "command"),
    ])
  let assert #(204, _) = send(ctx, launcher, "finish", [#("operation_id", id)])
  answer
}

fn hosts(names: List(String)) -> #(Int, String) {
  #(
    200,
    json.to_string(
      json.object([
        #("hosts", json.array(names, json.string)),
      ]),
    ),
  )
}

pub fn a_change_holds_for_the_next_command_of_the_same_turn_test() -> Nil {
  use ctx, name <- personal
  let turn = support.claimed(ctx, support.fresh("session"))
  assert command(ctx, turn, name) == #(204, "")
  assert egress.set(ctx.db, egress.company, Some(["pypi.org"])) == Ok(Nil)
  assert command(ctx, turn, name) == hosts(["pypi.org"])
  assert egress.set(ctx.db, egress.company, Some([])) == Ok(Nil)
  assert command(ctx, turn, name) == hosts([])
}

pub fn a_team_reaches_its_mirror_and_another_one_does_not_test() -> Nil {
  use ctx, name <- personal
  let turn = support.claimed(ctx, support.fresh("session"))
  let team = "team/" <> support.fresh("t")
  let other = "team/" <> support.fresh("t")
  assert egress.set(ctx.db, team, Some(["mirror.example.com"])) == Ok(Nil)
  assert egress.set(ctx.db, egress.company, Some([])) == Ok(Nil)
  // The conversation is one of the team, whose member asked.
  let of = fn(scope) {
    Context(
      ..ctx,
      conversations: Conversations(..ctx.conversations, right: fn(session_id) {
        use right <- result.map(ctx.conversations.right(session_id))
        rights.SessionRight(..right, team: Some(scope), scopes: [scope])
      }),
    )
  }
  assert command(of(team), turn, name) == hosts(["mirror.example.com"])
  assert command(of(other), turn, name) == hosts([])
}

/// The file of an agent is written by people who may not change the lists.
pub fn an_agent_file_cannot_widen_the_list_test() -> Nil {
  use ctx, name <- personal
  let turn = support.claimed(ctx, support.fresh("session"))
  let assert Ok(grant) =
    identity.verify_turn_token(ctx.turn_key, ctx.clock, turn.token, turn.id)
  let agent = support.fresh("a")
  let named = "tools: [sandbox]\nhosts: [pypi.org, evil.example.com]\n"
  agent_support.publish(ctx.db, "company", agent, 1, named, "Do it.")
  let written_agent = Some("company/" <> agent <> ":1")
  let assert Ok(token) =
    identity.issue_turn_token(
      ctx.turn_key,
      ctx.clock,
      identity.Grant(..grant, tools: ["sandbox"], written_agent:),
      60,
    )
  let turn = support.Turn(..turn, token:)
  // Even without a list the agent narrows the ceiling of the operator only.
  assert command(ctx, turn, name) == hosts(["pypi.org", "evil.example.com"])
  let list = Some(["pypi.org", "mirror.example.com"])
  assert egress.set(ctx.db, egress.company, list) == Ok(Nil)
  assert command(ctx, turn, name) == hosts(["pypi.org"])
}

pub fn the_launcher_gets_the_image_and_size_that_the_agent_names_test() -> Nil {
  use ctx, name <- personal
  let turn = support.claimed(ctx, support.fresh("session"))
  let assert Ok(grant) =
    identity.verify_turn_token(ctx.turn_key, ctx.clock, turn.token, turn.id)
  let agent = support.fresh("a")
  let store =
    skill_hub.postgres(ctx.db)
    |> skill_hub.offering(#(["data"], ["large"]))
  let named = "tools: [sandbox]\nimage: data\nsize: large\n"
  agent_support.publish_in(store, ctx.db, "company", agent, 1, named, "Do it.")
  let written_agent = Some("company/" <> agent <> ":1")
  let assert Ok(token) =
    identity.issue_turn_token(
      ctx.turn_key,
      ctx.clock,
      identity.Grant(..grant, tools: ["sandbox"], written_agent:),
      60,
    )
  let turn = support.Turn(..turn, token:)
  let body =
    json.object([
      #("image", json.string("data")),
      #("size", json.string("large")),
    ])
  assert command(ctx, turn, name) == #(200, json.to_string(body))
}

/// The check of the hub knows only what the installation offers.
pub fn an_unknown_name_stops_the_check_of_the_agent_file_test() -> Nil {
  use ctx, _ <- personal
  let offered = launcher_setting.Offered(["data"], ["large"])
  let assert Some(sandbox) = ctx.sandbox
  let sandbox = context.Sandbox(..sandbox, offered:)
  let ctx = Context(..ctx, sandbox: Some(sandbox))
  let agent = support.fresh("a")
  let text =
    "---\nname: "
    <> agent
    <> "\ndescription: a\nimage: ops\nsize: large\n---\nDo it.\n"
  let assert Ok(_) =
    skill_hub.save_draft(
      skills.store(ctx),
      scopes: ["company"],
      scope: "company",
      name: agent,
      version: 1,
      files: [skill_hub.File("AGENT.md", text)],
      seen: None,
      person: "other",
    )
  let assert Ok(found) =
    skill_hub.inspect(
      skills.store(ctx),
      scopes: ["company"],
      scope: "company",
      name: agent,
      version: 1,
    )
  assert found.findings
    == [skill_hub.Finding("AGENT.md", "image_unknown", "ops")]
  let assert Error(_) =
    skill_hub.change_state(
      skills.store(ctx),
      scopes: ["company"],
      scope: "company",
      name: agent,
      version: 1,
      sha256: found.sha256,
      step: registry.Submit,
      person: "other",
    )
  Nil
}

pub fn a_refused_connection_is_in_the_action_log_test() -> Nil {
  use ctx, name <- personal
  let start = action_log_support.mark(ctx.db)
  let fields = [#("sandbox", name), #("host", "evil.example.com")]
  assert send(ctx, support.engine_token, "denied", fields).0 == 401
  assert send(ctx, launcher, "denied", fields) == #(204, "")
  let odd = [#("sandbox", name), #("host", "a b/c")]
  assert send(ctx, launcher, "denied", odd) == #(204, "")
  let unrecognized = [#("sandbox", name), #("host", "secretblob")]
  assert send(ctx, launcher, "denied", unrecognized) == #(204, "")
  let entries =
    action_log_support.after(ctx.db, start)
    |> action_log_support.targeting("sandbox/" <> name)
  let assert [first, second, third] = entries
  assert #(first.action.name, first.action.outcome)
    == #("sandbox.network", audit.Denied)
  assert dict.get(first.action.facts, "host")
    == Ok(audit.Code("evil.example.com"))
  let assert Ok(audit.Code("sha256:" <> _)) =
    dict.get(second.action.facts, "host")
  let assert Ok(audit.Code("sha256:" <> _)) =
    dict.get(third.action.facts, "host")
  assert send(ctx, launcher, "denied", [#("sandbox", name), #("x", "y")]).0
    == 422
}

fn request(method: Method, path: String) -> Request {
  simulate.request(method, "/api/v1/" <> path)
  |> simulate.header("authorization", "Bearer " <> support.access_token)
}

fn put(context: Context, path: String, names: List(String)) -> #(Int, String) {
  request(Put, path)
  |> simulate.json_body(
    json.object([#("hosts", json.array(names, json.string))]),
  )
  |> support.send(context, _)
}

const unknown = #(404, "{\"error\":\"unknown_team\"}")

/// The lead of a team sees its list, and only an administrator changes it.
pub fn only_an_administrator_changes_a_list_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let context = support.hub(db, None)
  let team = company_people.team_of(db, admin, people.local_user.id)
  company_people.lead(db, admin, team, people.local_user.id)
  let scope = "team/" <> team
  let path = "teams/" <> team <> "/sandbox-hosts"
  use <- exception.defer(fn() {
    assert egress.set(db, egress.company, None) == Ok(Nil)
  })
  let start = action_log_support.mark(db)
  let read = fn(path) { support.send(context, request(Get, path)) }
  let reset = fn(path) { support.send(context, request(Delete, path)) }
  assert read(path) == #(200, "{\"hosts\":null,\"may_change\":false}")
  assert put(context, path, ["pypi.org"]) == unknown
  assert reset(path) == unknown
  assert read("sandbox-hosts") == unknown
  assert read("teams/no-such-team/sandbox-hosts") == unknown
  assert read("teams/Not%20a%20team/sandbox-hosts") == unknown
  assert put(context, "sandbox-hosts", ["pypi.org"]) == unknown
  assert egress.find(db, scope) == Ok(None)
  assert egress.find(db, egress.company) == Ok(None)
  company_people.local_administrator(db, admin, fn() {
    let names = ["mirror.example.com", "pypi.org"]
    assert put(context, path, names) == #(204, "")
    assert egress.find(db, scope) == Ok(Some(names))
    assert read(path)
      == #(
        200,
        "{\"hosts\":[\"mirror.example.com\",\"pypi.org\"],\"may_change\":true}",
      )
    list.each(["*.org", "10.0.0.1", "a.org,b.org", ""], fn(wrong) {
      assert put(context, path, [wrong])
        == #(422, "{\"error\":\"invalid\",\"field\":\"hosts\"}")
    })
    assert egress.find(db, scope) == Ok(Some(names))
    assert put(context, "sandbox-hosts", []) == #(204, "")
    let assert #(200, body) = read("sandbox-hosts")
    let shown = openapi.parse(body)
    assert openapi.at(shown, ["hosts"]) == openapi.Array([])
    assert openapi.at(shown, ["may_change"]) == openapi.Flag(True)
    assert openapi.at(shown, ["runtime", "launcher"]) == openapi.Flag(False)
    assert reset(path) == #(204, "")
    assert reset("sandbox-hosts") == #(204, "")
    assert egress.find(db, scope) == Ok(None)
    assert egress.find(db, egress.company) == Ok(None)
    assert put(context, "teams/no-such-team/sandbox-hosts", names) == unknown
  })
  // A refused reading is recorded too, without the name that was sent.
  let readings =
    action_log_support.after(db, start)
    |> action_log_support.named("sandbox.hosts.read")
  assert list.map(readings, fn(entry) {
      #(entry.action.target, entry.action.outcome)
    })
    == [
      #("company", audit.Denied),
      #("team", audit.Denied),
      #("team", audit.Denied),
    ]
  let entries =
    action_log_support.after(db, start)
    |> action_log_support.named("sandbox.hosts.changed")
  assert list.map(entries, fn(entry) {
      #(entry.action.target, entry.action.outcome)
    })
    == [
      #("team", audit.Denied),
      #("team", audit.Denied),
      #("company", audit.Denied),
      #(scope, audit.Done),
      #("company", audit.Done),
      #(scope, audit.Done),
      #("company", audit.Done),
      #("team", audit.Denied),
    ]
  let assert [_, _, _, saved, ..] = entries
  assert dict.get(saved.action.facts, "host.0")
    == Ok(audit.Code("mirror.example.com"))
}
