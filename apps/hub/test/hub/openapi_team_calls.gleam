//// The calls of the operations on a conversation with the agent of a team:
//// success and each error.

import gleam/http.{Delete, Get, Post, Put}
import gleam/json
import gleam/option.{None, Some}
import gleam/string
import hub/agent_support
import hub/api_session_support
import hub/company_people
import hub/context.{type Context}
import hub/openapi.{type Operation}
import hub/openapi_broken as broken
import hub/openapi_calls
import hub/openapi_card_calls.{Agent}
import hub/openapi_conversation_calls as conversation_calls
import hub/openapi_erase_calls
import hub/openapi_file_calls
import hub/openapi_live_calls
import hub/openapi_question_calls
import hub/support
import people
import rights
import sessions
import storage
import wisp.{type Request}
import wisp/simulate

/// A team of the local user in a hub with sandboxes.
type Team {
  Team(context: Context, root: String, name: String, foreign: String)
}

pub fn team_operation(of: Operation) -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let context = support.with_sandboxes(support.hub(db, None))
  support.drain(context)
  let name = company_people.team_of(db, admin, people.local_user.id)
  let other =
    company_people.team_of(db, admin, company_people.someone(db, "Stranger").id)
  let root = fn(team) { "/api/v1/teams/" <> team <> "/sessions/" }
  let team = Team(context, root(name), name, root(other))
  let check_fails = broken.member_check_fails(context, _)
  let agent = Agent(context, team.root, fn() { claimed(team) }, check_fails)
  case of.method, of.path {
    Post, "/api/v1/teams/{team}/sessions/{name}/messages" ->
      send_message(of, team)
    Get, "/api/v1/teams/{team}/sessions/{name}" -> read_session(of, team)
    Delete, "/api/v1/teams/{team}/sessions/{name}/messages/{sequence}"
    | Put, "/api/v1/teams/{team}/sessions/{name}/queue"
    | Put, "/api/v1/teams/{team}/sessions/{name}/settings"
    -> openapi_live_calls.change(of, agent)
    Delete, "/api/v1/teams/{team}/sessions/{name}"
    | Put, "/api/v1/teams/{team}/sessions/{name}/title"
    -> {
      let start = fn(name) {
        let assert #(202, _) =
          support.send(context, message(team.root, name, "r-1", "Hello"))
        Nil
      }
      let foreign = team.foreign <> support.fresh("s")
      conversation_calls.change(
        of,
        conversation_calls.Agent(context, team.root, foreign, start),
      )
    }
    Post, "/api/v1/teams/{team}/sessions/{name}/turns/{turn_id}/stop" ->
      stop_turn(of, team)
    Post, "/api/v1/teams/{team}/sessions/{name}/turns/{turn_id}/approvals/{id}"
    -> openapi_card_calls.card_calls(of, agent)
    Post, "/api/v1/teams/{team}/sessions/{name}/turns/{turn_id}/questions/{id}"
    -> openapi_question_calls.question_calls(of, agent)
    Delete, "/api/v1/teams/{team}/sessions/{name}/content" ->
      openapi_erase_calls.conversation(
        of,
        context,
        team.root,
        team.foreign <> support.fresh("s"),
      )
    _, "/api/v1/teams/{team}/sessions/{name}/files" <> _ ->
      openapi_file_calls.file_calls(
        of,
        openapi_file_calls.Place(context, team.root, team.foreign <> "s"),
      )
    _, path -> panic as { "no calls test for " <> path }
  }
}

fn message(
  root: String,
  session: String,
  key: String,
  text: String,
) -> Request {
  openapi_calls.post(root <> session <> "/messages", key, [
    #("text", json.string(text)),
  ])
}

/// A new conversation with a message, and the id of its session.
fn asked(team: Team, text: String) -> #(String, String) {
  let session = support.fresh("s")
  let assert #(202, _) =
    support.send(team.context, message(team.root, session, "r-1", text))
  let assert Ok(id) =
    rights.find_team_session(
      rights.postgres(team.context.db),
      person: people.local_user.id,
      team: team.name,
      name: session,
    )
  #(session, id)
}

fn claimed(team: Team) -> #(String, support.Turn) {
  let question = support.fresh("question")
  let #(session, _) = asked(team, question)
  let #(claim_key, body) = support.claim_until(team.context, question, 1000)
  let turn =
    support.Turn(
      id: support.text_of(body, "turn_id"),
      token: support.text_of(body, "token"),
      claim_key:,
    )
  #(session, turn)
}

fn fail(team: Team, turn: support.Turn) -> Nil {
  let assert Ok(_) =
    sessions.fail_turn(
      team.context.turns,
      turn_id: turn.id,
      claim_number: 1,
      code: "broken",
    )
  Nil
}

fn send_message(of: Operation, team: Team) -> Nil {
  let context = team.context
  let session = support.fresh("s")
  let say = fn(name, key, text) { message(team.root, name, key, text) }
  let path = team.root <> session <> "/messages"
  let request = say(session, "r-1", "Hello")
  let try = fn(context, status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  let accepted = try(context, 202, request)
  let talked = team.root <> support.fresh("s") <> "/messages"
  let with_agent = fn(agent) {
    openapi_calls.post(talked, "r-1", [
      #("text", json.string("Hello")),
      #("agent", json.string(agent)),
    ])
  }
  let agent = support.fresh("a")
  agent_support.publish(context.db, "company", agent, 1, "", "Help.")
  let without = context.Context(..context, sandbox: None)
  let refused = try(without, 409, request)
  assert refused.1 == "{\"error\":\"no_sandbox\"}"
  openapi_calls.covered(of, [
    accepted,
    refused,
    try(context, 404, with_agent("company/another")),
    try(context, 202, with_agent("company/" <> agent)),
    try(context, 409, with_agent("company/another")),
    try(context, 202, request),
    try(context, 412, openapi_calls.switch_model(path)),
    try(context, 409, say(session, "r-1", "Other")),
    try(
      broken.accept_fails(context, sessions.TurnIdReused),
      409,
      say(session, "r-2", "Hello"),
    ),
    try(context, 401, openapi_calls.without_token(request)),
    try(context, 403, api_session_support.without_form_key(context, request)),
    try(context, 404, message(team.foreign, session, "r-1", "Hello")),
    try(
      context,
      400,
      openapi_calls.raw(openapi_calls.post(path, "r-3", []), "{"),
    ),
    try(context, 413, say(session, "r-3", string.repeat("a", 200_000))),
    try(context, 415, simulate.string_body(request, "Hello")),
    try(context, 422, openapi_calls.post(path, "r-3", [])),
    try(context, 422, say("a.b", "r-3", "Hello")),
    try(context, 422, say(session, "a.b", "Hello")),
    try(context, 422, say(session, "r-3", "  ")),
    try(context, 422, say(session, "r-3", "a\u{0000}")),
    try(context, 422, say(session, "r-3", string.repeat("a", 32_001))),
    try(context, 422, openapi_calls.with_unknown_file(path, 1)),
    try(
      broken.accept_fails(context, sessions.StoreDefect("synthetic")),
      500,
      request,
    ),
    try(broken.member_check_fails(context, rights.TryAgain), 503, request),
  ])
}

fn read_session(of: Operation, team: Team) -> Nil {
  let context = team.context
  let read = fn(context, status, path) {
    openapi_calls.expect(context, of, status, openapi_calls.get(path))
  }
  let #(session, turn) = claimed(team)
  let running = read(context, 200, team.root <> session)
  fail(team, turn)
  let failed = read(context, 200, team.root <> session)
  assert string.contains(failed.1, "\"state\":\"failed\"")
  openapi_calls.covered(of, [
    running,
    failed,
    openapi_calls.expect(
      context,
      of,
      401,
      openapi_calls.without_token(openapi_calls.get(team.root <> session)),
    ),
    read(context, 404, team.foreign <> session),
    read(context, 404, team.root <> support.fresh("s")),
    read(context, 422, team.root <> "a.b"),
    read(
      broken.cost_fails(context, storage.Defect("synthetic")),
      500,
      team.root <> session,
    ),
    read(
      broken.member_check_fails(context, rights.TryAgain),
      503,
      team.root <> session,
    ),
  ])
}

fn stop_turn(of: Operation, team: Team) -> Nil {
  let context = team.context
  let request = fn(root, session, turn_id) {
    openapi_calls.post(
      root <> session <> "/turns/" <> turn_id <> "/stop",
      "s",
      [],
    )
  }
  let stop = fn(context, status, session, turn_id) {
    openapi_calls.expect(
      context,
      of,
      status,
      request(team.root, session, turn_id),
    )
  }
  let #(queued, id) = asked(team, "Hello")
  let assert Ok([sessions.Entry(turn: Some(waiting), ..)]) =
    sessions.read_session(context.turns, session_id: id)
  let id = waiting.turn_id
  let stopped = stop(context, 200, queued, id)
  let #(session, turn) = claimed(team)
  let stopping = stop(context, 200, session, turn.id)
  assert stopping.1 == "{\"state\":\"stopping\"}"
  let #(failed, ended) = claimed(team)
  fail(team, ended)
  openapi_calls.covered(of, [
    stopped,
    stopping,
    stop(context, 409, failed, ended.id),
    openapi_calls.expect(
      context,
      of,
      401,
      openapi_calls.without_token(request(team.root, queued, id)),
    ),
    openapi_calls.expect(
      context,
      of,
      403,
      api_session_support.without_form_key(
        context,
        request(team.root, queued, id),
      ),
    ),
    openapi_calls.expect(context, of, 404, request(team.foreign, queued, id)),
    stop(context, 404, queued, support.fresh("turn")),
    stop(context, 422, "a.b", id),
    stop(context, 422, queued, "a.b"),
    stop(
      broken.member_check_fails(context, rights.Failed("synthetic")),
      500,
      queued,
      id,
    ),
    stop(broken.member_check_fails(context, rights.TryAgain), 503, queued, id),
  ])
}
