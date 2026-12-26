//// Rules that name who may allow a tool, and an agent shared with a chosen
//// person (ADR-0113).

import approval_rules
import audit
import exception
import gleam/http.{Get, Post, Put}
import gleam/json
import gleam/option
import gleam/string
import hub/action_log_support
import hub/agent_support
import hub/api_session_support.{type Browser}
import hub/autonomy
import hub/company_people
import hub/context.{type Context}
import hub/mcp/tools_support.{type Hub}
import hub/send_support.{type Card}
import hub/support.{type Turn}
import skill_hub
import wisp
import wisp/simulate

/// A hub at full autonomy where a rule names Ann for `find`, a tool that asks
/// nobody by its text.
fn ruled(run: fn(Hub, Context, Browser, String) -> Nil) -> Nil {
  use hub <- tools_support.hub_at(autonomy.Full, tools_support.Works, fn(_) {
    Nil
  })
  let #(company, ann, id) = api_session_support.company(hub.context, "Ann")
  let tool = hub.server <> "/find"
  let assert Ok(Nil) =
    approval_rules.put(hub.db, tool:, approvers: [id], person: "local")
  use <- exception.defer(fn() {
    let assert Ok(_) = approval_rules.remove(hub.db, tool)
  })
  run(hub, company, ann, id)
}

/// A turn of the local user that waits for a yes to `find`.
fn waiting(hub: Hub) -> #(String, Turn, Card) {
  let #(session, turn) = send_support.claimed(hub.context)
  let assert #(200, "{\"state\":\"waiting\"}") =
    tools_support.call(hub, turn, "c1", "find", "{\"id\":7}")
  let assert #(200, _) = send_support.wait(hub.context, turn)
  let assert [card] = send_support.cards(hub.context, session)
  #(session, turn, card)
}

fn send(context: Context, request: wisp.Request) -> #(Int, String) {
  let answer = api_session_support.answer(context, request)
  #(answer.status, simulate.read_body(answer))
}

fn decide(
  context: Context,
  browser: Browser,
  card: Card,
  decision: String,
) -> #(Int, String) {
  api_session_support.ask(browser, Post, "/api/v1/approvals/" <> card.id)
  |> api_session_support.with_key(browser.form_key)
  |> simulate.json_body(
    json.object([
      #("decision", json.string(decision)),
      #("action_digest", json.string(card.digest)),
    ]),
  )
  |> send(context, _)
}

fn waiting_for(context: Context, browser: Browser) -> String {
  let assert #(200, listed) =
    send(context, api_session_support.ask(browser, Get, "/api/v1/approvals"))
  listed
}

pub fn only_a_named_person_allows_the_call_test() -> Nil {
  use hub, company, ann, ann_id <- ruled
  let before = action_log_support.mark(hub.db)
  let #(session, turn, card) = waiting(hub)
  // The person of the conversation sees who they wait for and cannot answer.
  let assert #(200, shown) = support.read(hub.context, session)
  assert string.contains(shown, "\"waits_for\":[\"Ann")
  assert send_support.answer(hub.context, session, turn.id, card, "approve")
    == #(403, "{\"error\":\"not_an_approver\"}")
  // Somebody else does not learn that there is a question.
  let #(others, bob, _) = api_session_support.company(hub.context, "Bob")
  assert waiting_for(others, bob) == "{\"approvals\":[]}"
  assert decide(others, bob, card, "approve")
    == #(404, "{\"error\":\"unknown_approval\"}")
  assert tools_support.sends(hub) == 0
  assert string.contains(waiting_for(company, ann), card.id)
  let assert #(200, _) = decide(company, ann, card, "approve")
  let turn = send_support.resume(hub.context, session)
  let assert #(200, _) =
    tools_support.call(hub, turn, "c1", "find", "{\"id\":7}")
  assert tools_support.sends(hub) == 1
  let assert [entry] =
    action_log_support.after(hub.db, before)
    |> action_log_support.named("approval.approved")
    |> action_log_support.targeting(card.id)
  assert entry.action.actor == audit.Person(ann_id)
}

pub fn a_no_of_a_named_person_sends_nothing_test() -> Nil {
  use hub, company, ann, _ <- ruled
  let #(session, _, card) = waiting(hub)
  let assert #(200, _) = decide(company, ann, card, "deny")
  let turn = send_support.resume(hub.context, session)
  assert send_support.content(tools_support.call(
      hub,
      turn,
      "c1",
      "find",
      "{\"id\":7}",
    ))
    == "not sent: the person denied this call"
  assert tools_support.sends(hub) == 0
}

pub fn a_tool_without_a_rule_asks_nobody_at_full_autonomy_test() -> Nil {
  use hub, _, _, _ <- ruled
  let #(session, turn) = send_support.claimed(hub.context)
  let assert #(200, _) =
    tools_support.call(hub, turn, "c1", "drop", "{\"id\":7}")
  assert tools_support.sends(hub) == 1
  assert send_support.cards(hub.context, session) == []
}

pub fn only_an_administrator_writes_rules_test() -> Nil {
  use db <- support.with_database
  let plain = support.hub(db, option.None)
  let #(context, admin, id) = api_session_support.company(plain, "Admin")
  let tool = support.fresh("crm") <> "/*"
  let write = fn(context, browser: Browser, tool, approvers) {
    api_session_support.ask(browser, Put, "/api/v1/approval-rules")
    |> api_session_support.with_key(browser.form_key)
    |> simulate.json_body(
      json.object([
        #("tool", json.string(tool)),
        #("approvers", json.array(approvers, json.string)),
      ]),
    )
    |> send(context, _)
  }
  let #(others, bob, bob_id) = api_session_support.company(plain, "Bob")
  assert write(others, bob, tool, [bob_id])
    == #(403, "{\"error\":\"forbidden\"}")
  use <- company_people.appointed(db, id)
  let assert #(422, _) = write(context, admin, "no tool", [bob_id])
  let assert #(422, _) = write(context, admin, tool, ["nobody"])
  let assert #(204, _) = write(context, admin, tool, [bob_id])
  let assert #(200, listed) =
    send(context, api_session_support.ask(admin, Get, "/api/v1/approval-rules"))
  assert string.contains(listed, tool) && string.contains(listed, bob_id)
  let assert #(204, _) = write(context, admin, tool, [])
  let assert #(200, listed) =
    send(context, api_session_support.ask(admin, Get, "/api/v1/approval-rules"))
  assert !string.contains(listed, tool)
}

pub fn an_agent_shared_with_one_person_is_theirs_alone_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let plain = support.hub(db, option.None)
  let #(context, bob, bob_id) = api_session_support.company(plain, "Bob")
  let #(others, carol, _) = api_session_support.company(plain, "Carol")
  let team =
    "team/"
    <> company_people.team_of(
      db,
      admin,
      company_people.someone(db, "Member").id,
    )
  let name = support.fresh("a")
  agent_support.publish(db, team, name, 1, "", "Answer briefly.")
  let listed = fn(context, browser) {
    let assert #(200, found) =
      send(
        context,
        api_session_support.ask(browser, Get, "/api/v1/written-agents"),
      )
    string.contains(found, name)
  }
  assert !listed(context, bob)
  let assert Ok(_) =
    skill_hub.change_access(
      skill_hub.postgres(db),
      scopes: [team],
      scope: team,
      name:,
      with: "personal/" <> bob_id,
      grant: skill_hub.given,
      seen: 0,
      person: admin,
    )
  assert listed(context, bob)
  assert !listed(others, carol)
}

/// A list of one call of `find` and one of `drop`, sent as the engine does.
fn list_of_both(hub: Hub, turn: Turn) -> #(Int, String) {
  let line = fn(tool) {
    "{\"tool\":\""
    <> hub.server
    <> "/"
    <> tool
    <> "\",\"arguments\":{\"id\":7}}"
  }
  support.call(hub.context, turn, turn.token, "send", "call", [
    #("call_id", json.string("c1")),
    #("tool", json.string("call_tools")),
    #("arguments", json.string(line("find") <> "\n" <> line("drop"))),
    #("whole", json.bool(True)),
  ])
}

/// Runs with a rule for `drop` too.
fn also_drop(hub: Hub, approver: String, run: fn() -> Nil) -> Nil {
  let tool = hub.server <> "/drop"
  let assert Ok(Nil) =
    approval_rules.put(hub.db, tool:, approvers: [approver], person: "local")
  use <- exception.defer(fn() {
    let assert Ok(_) = approval_rules.remove(hub.db, tool)
  })
  run()
}

pub fn a_list_that_other_people_allow_is_refused_test() -> Nil {
  use hub, _, _, _ <- ruled
  use <- also_drop(hub, "somebody-else")
  let #(session, turn) = send_support.claimed(hub.context)
  let assert #(200, refused) = list_of_both(hub, turn)
  assert string.contains(refused, "other people allow")
  assert tools_support.sends(hub) == 0
  assert send_support.cards(hub.context, session) == []
}

pub fn a_list_of_one_approver_is_one_question_to_them_test() -> Nil {
  use hub, company, ann, ann_id <- ruled
  use <- also_drop(hub, ann_id)
  let #(session, turn) = send_support.claimed(hub.context)
  assert list_of_both(hub, turn) == #(200, "{\"state\":\"waiting\"}")
  let assert #(200, _) = send_support.wait(hub.context, turn)
  let assert [card] = send_support.cards(hub.context, session)
  let assert #(200, _) = decide(company, ann, card, "approve")
  let turn = send_support.resume(hub.context, session)
  assert list_of_both(hub, turn)
    == #(200, "{\"state\":\"ready\",\"content\":\"\"}")
}
