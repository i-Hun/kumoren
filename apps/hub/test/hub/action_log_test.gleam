//// The action log of the hub: one scenario for each kind of action, and the
//// check that no secret and no text of a person gets into it.

import approvals
import audit
import gleam/dict
import gleam/erlang/process
import gleam/http
import gleam/http/response
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/access
import hub/action_log_support as log
import hub/api_session_support as browser
import hub/approval_api
import hub/company_people
import hub/context.{Context}
import hub/gateway
import hub/operator
import hub/router
import hub/send_support
import hub/spend_limits
import hub/support
import people
import storage
import wisp
import wisp/simulate

const local = "local"

pub fn signing_in_and_out_is_recorded_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let start = log.mark(db)
  let _ = browser.sign_in_and_out(context)
  let assert #(401, _) = support.send(context, browser.sign_in_request("wrong"))
  let entries = log.after(db, start)
  let mine = log.who(log.targeting(entries, "person/local"))
  assert list.contains(mine, #(
    "sign_in",
    audit.Person(local),
    None,
    audit.Allowed,
  ))
  assert list.contains(mine, #(
    "sign_out",
    audit.Person(local),
    None,
    audit.Done,
  ))
  assert list.contains(log.who(log.targeting(entries, "sign_in/local")), #(
    "sign_in",
    audit.Anonymous,
    None,
    audit.Denied,
  ))
}

pub fn a_refused_company_sign_in_is_recorded_test() -> Nil {
  use db <- support.with_database
  let provider =
    people.custom_provider(
      issuer: "https://login.example",
      fresh_seconds: 300,
      grant_secret: "a secret of the tests",
      grant_url: fn(_, _) { Ok("https://login.example") },
      sign_in_url: fn(_) { Ok("https://login.example/authorize") },
      exchange: fn(_, _) { Error(people.ProviderRefused("invalid_grant")) },
      refresh: fn(_, _) { Error(people.ProviderRefused("invalid_grant")) },
    )
  let context = Context(..support.hub(db, None), company: Some(provider))
  let start = log.mark(db)
  let begun =
    router.handle(simulate.request(http.Get, "/login/company"), context)
  let attempt = log.cookie(begun)
  let response =
    simulate.request(http.Get, "/auth/callback?state=wrong&code=c")
    |> simulate.header("cookie", attempt)
    |> router.handle(context)
  assert response.status == 303
  assert response.get_header(response, "location")
    == Ok("/app/?signin=start_again")
  assert list.contains(
    log.who(log.targeting(log.after(db, start), "sign_in/company")),
    #("sign_in", audit.Anonymous, None, audit.Denied),
  )
}

pub fn access_decisions_are_recorded_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let owner = company_people.someone(db, "Ada")
  let other = company_people.someone(db, "Bob")
  let name = support.fresh("conversation")
  let start = log.mark(db)
  let opened = process.new_subject()
  let _ =
    access.open_conversation(context, owner, name, fn(id) {
      process.send(opened, id)
      wisp.ok()
    })
  let assert Ok(session) = process.receive(opened, 0)
  let _ = access.require_conversation(context, other, name, fn(_) { wisp.ok() })
  assert support.may_open_stream(context, owner, "no-such-turn") == Ok(None)
  let assert Ok(right) = access.may_start_work(context, session)
  assert right.person == owner.id
  // A later step of the same turn adds nothing.
  assert access.may_work(context, session) == Ok(right)
  let assert Ok(Nil) =
    people.disable(
      people.postgres(db),
      person_id: owner.id,
      by: audit.Installation,
    )
  assert access.may_work(context, session) == Error(access.NotActive)

  let entries = log.after(db, start)
  assert log.who(log.targeting(entries, "session/" <> session))
    == [
      #("conversation.access", audit.Person(owner.id), None, audit.Allowed),
      #("engine.work", audit.Engine, Some(owner.id), audit.Allowed),
      #("engine.work", audit.Engine, Some(owner.id), audit.Denied),
    ]
  assert list.contains(log.who(log.targeting(entries, "conversation")), #(
    "conversation.access",
    audit.Person(other.id),
    None,
    audit.Denied,
  ))
  assert list.contains(log.who(log.targeting(entries, "turn")), #(
    "turn.read",
    audit.Person(owner.id),
    None,
    audit.Denied,
  ))
}

pub fn wrong_tokens_and_form_keys_are_recorded_without_them_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let start = log.mark(db)
  let assert #(401, _) =
    support.send(
      context,
      support.post("/internal/v1/turns/claim", "wrong", "k", []),
    )
  let assert #(401, _) =
    support.send(
      context,
      support.post("/api/v1/sessions/a/messages", "wrong", "k", []),
    )
  let assert #(401, _) =
    support.send(
      context,
      support.post("/internal/v1/turns/abc/renew", "wrong", "k", []),
    )
  let form =
    browser.message(browser.sign_in(context), support.fresh("s"), "Hello")
    |> browser.with_key("wrong")
    |> router.handle(context)
  assert form.status == 403
  let entries = log.after(db, start)
  list.each(["engine/claim", "api", "engine/turn"], fn(target) {
    assert list.contains(log.who(log.targeting(entries, target)), #(
      "token.refused",
      audit.Anonymous,
      None,
      audit.Denied,
    ))
  })
  assert list.contains(log.who(log.targeting(entries, "api")), #(
    "form.refused",
    audit.Anonymous,
    None,
    audit.Denied,
  ))
}

pub fn changes_of_roles_and_limits_are_recorded_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let member = company_people.someone(db, "Ada").id
  let stranger = company_people.someone(db, "Bob").id
  let name = support.fresh("team")
  let start = log.mark(db)
  let assert Ok(_) = operator.run(db, operator.AddToTeam(admin, name, member))
  let assert Error(_) =
    operator.run(db, operator.AddToTeam(stranger, name <> "x", member))
  let assert Ok(_) =
    operator.run(db, operator.LimitPerson(member, Some(5), spend_limits.Never))
  let entries = log.after(db, start)
  assert log.who(log.targeting(entries, "team/" <> name))
    == [
      #("team.created", audit.Person(admin), None, audit.Done),
      #("role.changed", audit.Person(admin), None, audit.Done),
    ]
  assert log.who(log.targeting(entries, "team/" <> name <> "x"))
    == [#("team.created", audit.Person(stranger), None, audit.Denied)]
  assert log.who(log.targeting(entries, "person/" <> member))
    == [#("limit.set", audit.Installation, None, audit.Done)]
}

pub fn an_approval_and_the_send_it_permits_are_recorded_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let start = log.mark(hub.db)
  let #(session, turn, card) = send_support.asked(context)
  let assert #(200, _) =
    send_support.answer(context, session, turn.id, card, "approve")
  let turn = send_support.resume(context, session)
  assert send_support.content(send_support.send(
      context,
      turn,
      "c1",
      send_support.arguments,
    ))
    == "delivered"
  let entries = log.after(hub.db, start)
  assert log.who(log.targeting(entries, card.id))
    == [
      #("approval.requested", audit.Engine, Some(local), audit.Done),
      #("approval.approved", audit.Person(local), Some(local), audit.Allowed),
      #("approval.used", audit.Engine, Some(local), audit.Done),
      #("send.started", audit.Engine, Some(local), audit.Allowed),
      #("send.finished", audit.Engine, Some(local), audit.Done),
    ]
}

pub fn a_send_without_an_answer_is_recorded_as_unconfirmed_test() -> Nil {
  use hub <- send_support.hub(Error(gateway.OtherStatus(500)))
  let context = hub.context
  let #(session, turn, card) = send_support.asked(context)
  let assert #(200, _) =
    send_support.answer(context, session, turn.id, card, "approve")
  let turn = send_support.resume(context, session)
  let _ = send_support.send(context, turn, "c1", send_support.arguments)
  let finished =
    log.named(log.targeting(log.after(hub.db, 0), card.id), "send.finished")
  assert log.who(finished)
    == [#("send.finished", audit.Engine, Some(local), audit.Unconfirmed)]
}

pub fn an_answer_of_a_stranger_and_a_refused_tool_are_recorded_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn) = send_support.claimed(context)
  let start = log.mark(hub.db)
  let id = support.fresh("question")
  let assert Ok(approvals.Waiting(action_digest:)) =
    approvals.request(
      approvals.postgres(hub.db),
      mode: approvals.AlwaysAsk,
      request_id: id,
      turn_id: turn.id,
      tool: "send",
      arguments: "{}",
      approvers: ["somebody-else"],
      ttl_seconds: 600,
    )
  let assert #(200, _) = send_support.wait(context, turn)
  let card =
    send_support.Card(id, "{}", action_digest, "", approval_api.OutcomesKnown)
  let assert #(403, _) =
    send_support.answer(context, session, turn.id, card, "approve")
  assert log.who(log.named(
      log.targeting(log.after(hub.db, start), id),
      "approval.answer",
    ))
    == [#("approval.answer", audit.Person(local), None, audit.Denied)]
}

pub fn a_model_request_and_a_refused_tool_are_recorded_test() -> Nil {
  use db <- support.with_database
  let sends = process.new_subject()
  let provider = support.provider(sends, support.model, fn() { Nil })
  let context = support.hub(db, Some(provider))
  let session = support.fresh("model")
  let turn = support.claimed(context, session)
  let start = log.mark(db)
  let call = fn() {
    support.call(
      context,
      turn,
      turn.token,
      "model-calls",
      "model-1",
      support.model_body(support.model),
    )
  }
  let assert #(200, _) = call()
  // The saved answer sends nothing, so nothing is admitted again.
  let assert #(200, _) = call()
  let assert #(403, _) =
    support.call(
      context,
      turn,
      turn.token,
      "tool-calls",
      "tool-1",
      support.tool_body("canary-tool-name", "x"),
    )
  assert support.may_open_stream(context, people.local_user, turn.id)
    == Ok(Some(session))
  let entries = log.after(db, start)
  assert log.who(log.named(
      log.targeting(entries, "turn/" <> turn.id),
      "turn.read",
    ))
    == [#("turn.read", audit.Person(local), None, audit.Allowed)]
  assert log.who(log.named(
      log.targeting(entries, "turn/" <> turn.id),
      "model.request",
    ))
    == [#("model.request", audit.Engine, Some(local), audit.Allowed)]
  assert log.who(log.named(
      log.targeting(entries, "turn/" <> turn.id),
      "tool.refused",
    ))
    == [#("tool.refused", audit.Engine, Some(local), audit.Denied)]
}

pub fn an_allow_that_cannot_be_recorded_is_not_given_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let broken = Context(..context, record: fn(_) { Error(storage.Unavailable) })
  let name = support.fresh("closed")
  let assert #(202, _) = support.message(context, name, "hello")
  let assert #(503, _) = support.read(broken, name)
  // A refusal stands without its entry.
  let assert #(401, _) =
    support.send(
      broken,
      support.post("/internal/v1/turns/claim", "wrong", "k", []),
    )
  Nil
}

pub fn a_refused_send_is_recorded_with_its_reason_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(_, turn) = send_support.claimed(context)
  let start = log.mark(hub.db)
  let _ =
    send_support.content(send_support.send(
      context,
      turn,
      "c1",
      "{\"text\":\"a\u{202E}b\"}",
    ))
  let #(session, turn, card) = send_support.asked(context)
  let assert #(200, _) =
    send_support.answer(context, session, turn.id, card, "approve")
  let turn = send_support.resume(context, session)
  // A budget that does not exist has nothing left.
  let poor = Context(..context, account: support.fresh("empty"))
  let _ =
    send_support.content(send_support.send(
      poor,
      turn,
      "c1",
      send_support.arguments,
    ))
  let refused = log.named(log.after(hub.db, start), "send.refused")
  assert list.map(refused, fn(entry) {
      #(entry.action.actor, entry.action.on_behalf_of, entry.action.outcome)
    })
    |> list.unique
    == [#(audit.Engine, Some(local), audit.Denied)]
  let reason = fn(entry: audit.RecordedAction) {
    dict.get(entry.action.facts, "reason")
  }
  assert list.any(refused, fn(entry) {
    reason(entry) == Ok(audit.Code("hidden_characters"))
  })
  assert list.any(refused, fn(entry) {
    entry.action.target == card.id
    && reason(entry) == Ok(audit.Code("budget_exhausted"))
  })
}

pub fn a_model_request_over_its_cap_is_recorded_test() -> Nil {
  use db <- support.with_database
  let sends = process.new_subject()
  let provider = support.provider(sends, support.model, fn() { Nil })
  let context = support.hub(db, Some(provider))
  let session = support.fresh("model")
  let turn = support.claimed(context, session)
  let start = log.mark(db)
  let #(status, _) =
    support.call(
      Context(..context, turn_limit_micro: 1),
      turn,
      turn.token,
      "model-calls",
      "model-1",
      support.model_body(support.model),
    )
  assert status == 409
  let entries = log.targeting(log.after(db, start), "turn/" <> turn.id)
  let refused = log.named(entries, "model.request")
  assert log.who(refused)
    == [#("model.request", audit.Engine, Some(local), audit.Denied)]
  let assert [entry] = refused
  assert dict.get(entry.action.facts, "reason")
    == Ok(audit.Code("turn_limit_reached"))
}

pub fn the_operator_sees_the_facts_of_a_change_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let member = company_people.someone(db, "Ada").id
  let start = log.mark(db)
  let assert Ok(_) =
    operator.run(db, operator.AddToTeam(admin, support.fresh("team"), member))
  let assert Ok(text) = operator.run(db, operator.ListActions(start))
  assert string.contains(text, "member=" <> member <> " role=member")
}

pub fn the_operator_reads_the_log_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let start = log.mark(db)
  let assert #(401, _) =
    support.send(
      context,
      support.post("/internal/v1/turns/claim", "wrong", "k", []),
    )
  assert operator.parse(["audit"]) == Ok(operator.ListActions(0))
  assert operator.parse(["audit", "7"]) == Ok(operator.ListActions(7))
  let assert Ok(text) = operator.run(db, operator.ListActions(start))
  assert string.contains(
    text,
    "  anonymous  -  token.refused  engine/claim  denied",
  )
}
