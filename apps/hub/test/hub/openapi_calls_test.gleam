//// Every operation of `docs/openapi.json` through the server: success and each
//// error. An operation must show every status that the document lists for it.
//// Each test walks one area of the document, because a test has 50 seconds.
//// `area` puts every operation into one, so an operation without calls fails.

import gleam/http.{Delete, Get, Post, Put}
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/agent_support
import hub/api_session_support
import hub/company_people
import hub/context.{type Context}
import hub/openapi.{type Operation, Operation}
import hub/openapi_account_calls
import hub/openapi_agent_calls
import hub/openapi_audit_calls
import hub/openapi_board_calls
import hub/openapi_broken as broken
import hub/openapi_browser_session_calls
import hub/openapi_calls
import hub/openapi_card_calls
import hub/openapi_connection_calls
import hub/openapi_conversation_calls
import hub/openapi_dictation_calls
import hub/openapi_erase_calls
import hub/openapi_event_calls
import hub/openapi_file_calls
import hub/openapi_host_calls
import hub/openapi_key_calls
import hub/openapi_live_calls
import hub/openapi_mcp_server_calls
import hub/openapi_memory_calls
import hub/openapi_people_calls
import hub/openapi_question_calls
import hub/openapi_skill_calls
import hub/openapi_skill_sharing_calls
import hub/openapi_speech_calls
import hub/openapi_team_calls
import hub/openapi_trigger_calls
import hub/openapi_webhook_calls
import hub/openapi_wiki_calls
import hub/send_support
import hub/support
import rights
import sessions
import storage
import wisp.{type Request}
import wisp/simulate

type Area {
  Memories
  Board
  Teams
  Roles
  Sharing
  Skills
  Keys
  Notifications
  Triggers
  Wiki
  /// Whatever no other area takes, so also an operation that nobody calls.
  Rest
}

fn area(path: String) -> Area {
  case path {
    "/api/v1/wiki/" <> _ -> Wiki
    "/api/v1/memories" <> _ | "/api/v1/teams/{team}/memories" <> _ -> Memories
    "/api/v1/teams/{team}/board" <> _ -> Board
    "/api/v1/teams"
    | "/api/v1/teams/{team}/members" <> _
    | "/api/v1/mattermost" <> _
    | "/api/v1/background"
    | "/api/v1/instructions" -> Roles
    "/api/v1/teams/{team}/keys" -> Keys
    "/api/v1/teams/{team}/sandbox-hosts" -> Rest
    "/api/v1/teams/" <> _ -> Teams
    "/api/v1/skills/{name}/access" | "/api/v1/skill-proposals" <> _ -> Sharing
    "/api/v1/skills" <> _ | "/api/v1/skill-imports" -> Skills
    "/api/v1/notifications" | "/api/v1/keys/{id}/notifications" -> Notifications
    "/api/v1/keys" <> _ -> Keys
    "/api/v1/triggers" <> _ -> Triggers
    _ -> Rest
  }
}

pub fn every_operation_on_memories_answers_as_described_test() -> Nil {
  walk(Memories)
}

pub fn every_operation_on_the_board_answers_as_described_test() -> Nil {
  walk(Board)
}

pub fn every_operation_on_teams_answers_as_described_test() -> Nil {
  walk(Teams)
}

pub fn every_operation_on_roles_and_accounts_answers_as_described_test() -> Nil {
  walk(Roles)
}

pub fn every_operation_on_skill_sharing_answers_as_described_test() -> Nil {
  walk(Sharing)
}

pub fn every_operation_on_skills_answers_as_described_test() -> Nil {
  walk(Skills)
}

pub fn every_operation_on_keys_answers_as_described_test() -> Nil {
  walk(Keys)
}

pub fn every_operation_on_notifications_answers_as_described_test() -> Nil {
  walk(Notifications)
}

pub fn every_operation_on_triggers_answers_as_described_test() -> Nil {
  walk(Triggers)
}

pub fn every_operation_on_the_wiki_answers_as_described_test() -> Nil {
  walk(Wiki)
}

pub fn every_other_operation_answers_as_described_test() -> Nil {
  walk(Rest)
}

fn walk(wanted: Area) -> Nil {
  let operations =
    openapi.documented_operations(openapi.document())
    |> list.filter(fn(of) { area(of.path) == wanted })
  assert operations != []
  use of <- list.each(operations)
  case wanted {
    Memories -> openapi_memory_calls.memory_operation(of)
    Board -> openapi_board_calls.board_operation(of)
    Teams -> openapi_team_calls.team_operation(of)
    Roles -> openapi_account_calls.account_operation(of)
    Sharing -> openapi_skill_sharing_calls.sharing_operation(of)
    Skills -> openapi_skill_calls.skill_operation(of)
    Keys -> openapi_key_calls.key_operation(of)
    Notifications -> openapi_webhook_calls.webhook_operation(of)
    Triggers -> openapi_trigger_calls.trigger_operation(of)
    Wiki -> openapi_wiki_calls.wiki_operation(of)
    Rest -> other_operation(of)
  }
}

fn other_operation(of: Operation) -> Nil {
  case of.method, of.path {
    _, "/api/v1/sandbox-hosts" | _, "/api/v1/teams/{team}/sandbox-hosts" ->
      openapi_host_calls.host_operation(of)
    Delete, "/api/v1/people/{id}/content" -> openapi_erase_calls.person(of)
    _, "/api/v1/people" <> _ -> openapi_people_calls.people_operation(of)
    Delete, "/api/v1/sessions/{name}/content" -> own_erasure(of)
    _, "/api/v1/sign-in" | _, "/api/v1/browser-session" | _, "/api/v1/me" ->
      openapi_browser_session_calls.session_operation(of)
    Get, "/api/v1/sessions"
    | Delete, "/api/v1/sessions/{name}"
    | Put, "/api/v1/sessions/{name}/title"
    -> openapi_conversation_calls.personal(of, foreign)
    _, "/api/v1/agents" -> openapi_browser_session_calls.agents(of)
    Get, "/api/v1/written-agents"
    | Get, "/api/v1/agent-parts"
    | Get, "/api/v1/agent-templates"
    -> openapi_agent_calls.agent_operation(of)
    Post, "/api/v1/dictation" -> openapi_dictation_calls.dictation_operation(of)
    Post, "/api/v1/speech" -> openapi_speech_calls.speech_operation(of)
    Get, "/api/v1/audit" -> openapi_audit_calls.audit_operation(of)
    Post, "/api/v1/sessions/{name}/messages" -> send_message(of)
    Delete, "/api/v1/sessions/{name}/messages/{sequence}"
    | Put, "/api/v1/sessions/{name}/queue"
    | Put, "/api/v1/sessions/{name}/settings"
    -> openapi_live_calls.personal(of)
    Get, "/api/v1/sessions/{name}" -> read_session(of)
    Post, "/api/v1/sessions/{name}/turns/{turn_id}/stop" -> stop_turn(of)
    Post, "/api/v1/sessions/{name}/turns/{turn_id}/approvals/{id}" ->
      openapi_card_calls.answer_card(of)
    Post, "/api/v1/sessions/{name}/turns/{turn_id}/questions/{id}" ->
      openapi_question_calls.answer_question(of)
    _, "/api/v1/sessions/{name}/files" <> _ -> own_files(of)
    Get, "/api/v1/board" -> read_board(of)
    Get, "/api/v1/spend"
    | Get, "/api/v1/spend/report"
    | Get, "/api/v1/limits"
    | Put, "/api/v1/limits/{kind}/{id}"
    -> openapi_account_calls.spend_operation(of)
    _, "/api/v1/connections" <> _ | Post, "/api/v1/login/accounts" ->
      openapi_connection_calls.connection_operation(of)
    Get, "/api/v1/turns/{turn_id}/events" -> openapi_event_calls.read_events(of)
    _, "/api/v1/mcp-servers" <> _ | _, "/api/v1/mcp-server-drafts" <> _ ->
      openapi_mcp_server_calls.server_operation(of)
    _, path -> panic as { "no calls test for " <> path }
  }
}

fn own_erasure(of: Operation) -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let root = "/api/v1/sessions/"
  openapi_erase_calls.conversation(of, context, root, root <> foreign(context))
}

/// The name of a conversation that the local user may not use.
fn foreign(context: Context) -> String {
  let person = company_people.someone(context.db, "Stranger")
  let assert Ok(session) =
    context.conversations.open(person.id, "theirs", support.fresh("s"))
  session
}

fn own_files(of: Operation) -> Nil {
  use db <- support.with_database
  let context = support.with_sandboxes(support.hub(db, None))
  let root = "/api/v1/sessions/"
  let foreign = root <> foreign(context)
  openapi_file_calls.file_calls(
    of,
    openapi_file_calls.Place(context, root, foreign),
  )
}

fn send_message(of: Operation) -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let session = support.fresh("s")
  let path = fn(name) { "/api/v1/sessions/" <> name <> "/messages" }
  let message = fn(name, key, text) {
    openapi_calls.post(path(name), key, [#("text", json.string(text))])
  }
  let request = message(session, "r-1", "Hello")
  let with_agent = fn(name, agent) {
    openapi_calls.post(path(name), "r-1", [
      #("text", json.string("Hello")),
      #("agent", json.string(agent)),
    ])
  }
  let try = fn(context, status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  let agent = support.fresh("a")
  agent_support.publish(db, "company", agent, 1, "", "Help.")
  let talked = support.fresh("s")
  let answers = [
    try(context, 202, with_agent(talked, "company/" <> agent)),
    try(context, 409, with_agent(talked, "company/another")),
    try(context, 404, with_agent(support.fresh("s"), "company/another")),
    try(context, 202, request),
    try(context, 202, request),
    try(context, 412, openapi_calls.switch_model(path(session))),
    try(context, 409, message(session, "r-1", "Other")),
    try(
      broken.accept_fails(context, sessions.TurnIdReused),
      409,
      message(session, "r-2", "Hello"),
    ),
    try(context, 401, openapi_calls.without_token(request)),
    try(context, 403, api_session_support.without_form_key(context, request)),
    try(context, 404, message(foreign(context), "r-1", "Hello")),
    try(
      context,
      400,
      openapi_calls.raw(openapi_calls.post(path(session), "r-3", []), "{"),
    ),
    try(context, 413, message(session, "r-3", string.repeat("a", 200_000))),
    try(context, 415, simulate.string_body(request, "Hello")),
    try(context, 422, openapi_calls.post(path(session), "r-3", [])),
    try(context, 422, message("a.b", "r-3", "Hello")),
    try(context, 422, message(session, "a.b", "Hello")),
    try(context, 422, message(session, "r-3", "  ")),
    try(context, 422, message(session, "r-3", "a\u{0000}")),
    try(context, 422, message(session, "r-3", string.repeat("a", 32_001))),
    try(context, 422, openapi_calls.with_unknown_file(path(session), 1)),
    try(context, 422, openapi_calls.with_unknown_file(path(session), 11)),
    try(broken.accept_fails(context, sessions.InvalidSandboxName), 422, request),
    try(
      broken.accept_fails(context, sessions.StoreDefect("synthetic")),
      500,
      request,
    ),
    try(broken.accept_fails(context, sessions.TryAgain), 503, request),
  ]
  openapi_calls.covered(of, answers)
}

fn read_path(session: String) -> String {
  "/api/v1/sessions/" <> session
}

fn read_session(of: Operation) -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let read = fn(context, status, session) {
    openapi_calls.expect(
      context,
      of,
      status,
      openapi_calls.get(read_path(session)),
    )
  }
  // A card of a waiting turn.
  let #(waiting, _, _) = send_support.asked(context)
  let shown = read(context, 200, waiting)
  assert string.contains(shown.1, "\"approval\":{")
  // Running with a correction, then each way to end.
  let session = support.fresh("s")
  let turn = support.claimed(context, session)
  let assert #(202, _) =
    support.send(
      context,
      openapi_calls.post(read_path(session) <> "/messages", "r-2", [
        #("text", json.string("Correction")),
      ]),
    )
  let running = read(context, 200, session)
  assert string.contains(running.1, "\"correction_read\":false")
  let done = support.fresh("s")
  let finished = support.claimed(context, done)
  let assert Ok(_) =
    sessions.complete_turn(
      context.turns,
      turn_id: finished.id,
      claim_number: 1,
      answer: "Answer",
      private_draft: "Draft",
    )
  let answered = read(context, 200, done)
  assert string.contains(answered.1, "\"state\":\"done\"")
  let assert #(200, _) =
    support.call(context, turn, turn.token, "fail", "f", [
      #("code", json.string("engine_died")),
    ])
  let failed = read(context, 200, session)
  assert string.contains(failed.1, "\"state\":\"failed\"")
  openapi_calls.covered(of, [
    shown,
    failed,
    openapi_calls.expect(
      context,
      of,
      401,
      openapi_calls.without_token(openapi_calls.get(read_path(done))),
    ),
    read(context, 404, support.fresh("s")),
    read(context, 422, "a.b"),
    read(broken.cost_fails(context, storage.Defect("synthetic")), 500, done),
    read(broken.cost_fails(context, storage.Unavailable), 503, done),
  ])
}

fn stop_request(session: String, turn_id: String) -> Request {
  openapi_calls.post(
    read_path(session) <> "/turns/" <> turn_id <> "/stop",
    "s",
    [],
  )
}

fn turn_of(context: Context, session: String) -> String {
  let assert Ok([sessions.Entry(turn: option.Some(turn), ..)]) =
    sessions.read_session(context.turns, session_id: session)
  turn.turn_id
}

fn stop_turn(of: Operation) -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let stop = fn(context, status, session, turn_id) {
    openapi_calls.expect(context, of, status, stop_request(session, turn_id))
  }
  let queued = support.fresh("s")
  let assert #(202, _) = support.message(context, queued, "Hello")
  let id = turn_of(context, queued)
  let stopped = stop(context, 200, queued, id)
  let session = support.fresh("s")
  let turn = support.claimed(context, session)
  let stopping = stop(context, 200, session, turn.id)
  assert stopping.1 == "{\"state\":\"stopping\"}"
  let read =
    openapi_calls.expect(
      context,
      Operation(Get, "/api/v1/sessions/{name}"),
      200,
      openapi_calls.get(read_path(session)),
    ).1
  assert string.contains(read, "\"state\":\"stopping\"")
  let failed = support.fresh("s")
  let ended = support.claimed(context, failed)
  let assert Ok(_) =
    sessions.fail_turn(
      context.turns,
      turn_id: ended.id,
      claim_number: 1,
      code: "broken",
    )
  openapi_calls.covered(of, [
    stopped,
    stopping,
    stop(context, 409, failed, ended.id),
    openapi_calls.expect(
      context,
      of,
      401,
      openapi_calls.without_token(stop_request(queued, id)),
    ),
    openapi_calls.expect(
      context,
      of,
      403,
      api_session_support.without_form_key(context, stop_request(queued, id)),
    ),
    stop(context, 404, support.fresh("s"), id),
    stop(context, 404, queued, support.fresh("turn")),
    stop(context, 422, "a.b", id),
    stop(context, 422, queued, "a.b"),
    stop(
      broken.owner_fails(context, rights.Failed("synthetic")),
      500,
      queued,
      id,
    ),
    stop(broken.owner_fails(context, rights.TryAgain), 503, queued, id),
  ])
}

fn read_board(of: Operation) -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let turn = support.claimed(context, support.fresh("s"))
  let tool = fn(fields: List(#(String, String))) {
    let body = list.map(fields, fn(f) { #(f.0, json.string(f.1)) })
    let assert #(200, answer) =
      support.call(context, turn, turn.token, "tasks", support.fresh("k"), body)
    answer
  }
  // One open task, and a closed one that the list shows without its body.
  let title = support.fresh("Open")
  tool([#("action", "add"), #("title", title), #("body", "Text")])
  let added = tool([#("action", "add"), #("title", "Closed")])
  let assert Some(id) = openapi.get(openapi.parse(added), ["task", "id"])
  let assert openapi.Text(id) = id
  tool([#("action", "done"), #("task", id)])
  let board = openapi_calls.get("/api/v1/board")
  let shown = openapi_calls.expect(context, of, 200, board)
  assert string.contains(shown.1, title)
  let refused =
    openapi_calls.expect(context, of, 401, openapi_calls.without_token(board))
  use away <- broken.boards_away(context)
  let unavailable = openapi_calls.expect(away, of, 503, board)
  use defect <- broken.boards_defect(context)
  openapi_calls.covered(of, [
    shown,
    refused,
    unavailable,
    openapi_calls.expect(defect, of, 500, board),
  ])
}
