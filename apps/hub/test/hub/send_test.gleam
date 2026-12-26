//// One yes of a person gives at most one send: the checks of ADR-0051 on a
//// real PostgreSQL and a synthetic receiver that counts sends.

import approvals
import audit
import gleam/dict
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http.{Get}
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/action_log_support
import hub/api_session_support
import hub/approval_api
import hub/context.{Context} as hub_context
import hub/gateway
import hub/send_support
import hub/support
import people
import pog
import sessions
import usage

const approved = #(200, "{\"state\":\"approved\",\"replayed\":false}")

pub fn one_yes_gives_exactly_one_send_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn) = send_support.claimed(context)
  assert send_support.send(context, turn, "c1", send_support.arguments)
    == send_support.waiting
  let assert [first] = cards_after_wait(context, session, turn)
  assert first.arguments == send_support.arguments
  assert first.earlier_calls == approval_api.OutcomesKnown
  assert support.states(context, session) == [sessions.Waiting]
  assert send_support.answer(context, session, turn.id, first, "approve")
    == approved
  assert send_support.answer(context, session, turn.id, first, "approve")
    == #(200, "{\"state\":\"approved\",\"replayed\":true}")
  let turn = send_support.resume(context, session)
  assert send_support.content(send_support.send(
      context,
      turn,
      "c1",
      send_support.arguments,
    ))
    == "delivered"
  assert send_support.content(send_support.send(
      context,
      turn,
      "c1",
      send_support.arguments,
    ))
    == "delivered"
  let assert [body] = send_support.received(hub.sends)
  assert string.contains(body, "\"arguments\":{\"text\":\"hello\"}")
  assert string.contains(body, "\"send_id\":\"" <> first.id <> "\"")
  assert string.length(first.id) <= 128
}

fn cards_after_wait(
  context: hub_context.Context,
  session: String,
  turn: support.Turn,
) -> List(send_support.Card) {
  let assert #(200, _) = send_support.wait(context, turn)
  send_support.cards(context, session)
}

pub fn asking_again_keeps_the_card_and_its_deadline_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn, first) = send_support.asked(context)
  assert send_support.wait(context, turn)
    == #(409, "{\"error\":\"claim_lost\"}")
  // The engine died while the turn waited: nobody else gets the turn.
  assert sessions.claim_turn(
      context.turns,
      turn.claim_key,
      60,
      sessions.without_sandboxes,
    )
    == Error(sessions.ClaimFinished)
  assert send_support.cards(context, session) == [first]
  assert send_support.answer(context, session, turn.id, first, "approve")
    == approved
  let turn = send_support.resume(context, session)
  assert send_support.content(send_support.send(
      context,
      turn,
      "c1",
      send_support.arguments,
    ))
    == "delivered"
  assert list.length(send_support.received(hub.sends)) == 1
}

pub fn an_engine_that_died_before_the_wait_asks_the_same_question_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn) = send_support.claimed(context)
  assert send_support.send(context, turn, "c1", send_support.arguments)
    == send_support.waiting
  let assert Ok(Some(before)) = approvals.open_question(hub.db, turn.id)
  let assert Ok(Nil) = sessions.release_claim(hub.db, turn.id, 1)
  let turn = send_support.resume(context, session)
  assert send_support.send(context, turn, "c1", send_support.arguments)
    == send_support.waiting
  assert approvals.open_question(hub.db, turn.id) == Ok(Some(before))
  assert send_support.received(hub.sends) == []
}

pub fn a_no_sends_nothing_and_other_arguments_get_a_new_card_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn, first) = send_support.asked(context)
  assert send_support.answer(context, session, turn.id, first, "deny")
    == #(200, "{\"state\":\"denied\",\"replayed\":false}")
  let turn = send_support.resume(context, session)
  assert string.contains(
    send_support.content(send_support.send(
      context,
      turn,
      "c1",
      send_support.arguments,
    )),
    "denied",
  )
  // The same call with other arguments is not what anybody saw.
  let mark = action_log_support.mark(hub.db)
  assert string.contains(
    send_support.content(send_support.send(
      context,
      turn,
      "c1",
      "{\"text\":\"changed\"}",
    )),
    "not sent",
  )
  let assert [refused] =
    action_log_support.named(
      action_log_support.after(hub.db, mark),
      "send.refused",
    )
  assert refused.action.outcome == audit.Denied
  assert dict.get(refused.action.facts, "reason")
    == Ok(audit.Code("reused_call_id"))
  assert send_support.send(context, turn, "c2", "{\"text\":\"changed\"}")
    == send_support.waiting
  let assert [second] = cards_after_wait(context, session, turn)
  assert second.id != first.id
  assert second.digest != first.digest
  assert send_support.received(hub.sends) == []
}

pub fn no_answer_until_the_deadline_sends_nothing_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = Context(..hub.context, approval_seconds: 1)
  let #(session, turn, card) = send_support.asked(context)
  process.sleep(1200)
  assert send_support.answer(context, session, turn.id, card, "approve")
    == #(409, "{\"error\":\"approval_expired\"}")
  let turn = send_support.resume(context, session)
  assert string.contains(
    send_support.content(send_support.send(
      context,
      turn,
      "c1",
      send_support.arguments,
    )),
    "deadline",
  )
  assert send_support.received(hub.sends) == []
}

pub fn a_stale_digest_or_an_unknown_card_is_refused_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn, card) = send_support.asked(context)
  let stale = send_support.Card(..card, digest: "sha256:00")
  assert send_support.answer(context, session, turn.id, stale, "approve")
    == #(409, "{\"error\":\"approval_stale\"}")
  let #(other, other_turn, _) = send_support.asked(context)
  assert send_support.answer(context, other, other_turn.id, card, "approve")
    == #(404, "{\"error\":\"unknown_approval\"}")
  assert send_support.answer(context, session, turn.id, card, "maybe")
    == #(422, "{\"error\":\"invalid_body\"}")
  assert support.states(context, session) == [sessions.Waiting]
  assert send_support.received(hub.sends) == []
}

pub fn a_right_that_is_gone_after_the_yes_sends_nothing_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn, card) = send_support.asked(context)
  assert send_support.answer(context, session, turn.id, card, "approve")
    == approved
  let turn = send_support.resume(context, session)
  let gone = Context(..context, is_active: fn(_) { Ok(False) })
  assert string.contains(
    send_support.content(send_support.send(
      gone,
      turn,
      "c1",
      send_support.arguments,
    )),
    "right",
  )
  assert send_support.received(hub.sends) == []
}

pub fn an_empty_budget_after_the_yes_sends_nothing_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn, card) = send_support.asked(context)
  assert send_support.answer(context, session, turn.id, card, "approve")
    == approved
  let turn = send_support.resume(context, session)
  let limit = fn(micro) {
    let assert Ok(Nil) =
      usage.set_budget(
        usage.postgres(hub.db),
        account: hub_context.account,
        period: hub_context.period,
        limit_micro: micro,
      )
  }
  let _ = limit(0)
  let text =
    send_support.content(send_support.send(
      context,
      turn,
      "c1",
      send_support.arguments,
    ))
  let _ = limit(1_000_000_000)
  assert string.contains(text, "budget")
  assert send_support.received(hub.sends) == []
}

pub fn a_hub_that_died_after_the_record_sends_nothing_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn, card) = send_support.asked(context)
  assert send_support.answer(context, session, turn.id, card, "approve")
    == approved
  let turn = send_support.resume(context, session)
  let assert Ok(Nil) =
    pog.transaction(hub.db, fn(tx) {
      approvals.use_for_send(
        tx,
        card.id,
        turn.id,
        "c1",
        "send",
        send_support.arguments,
      )
    })
  let found = send_support.send(context, turn, "c1", send_support.arguments)
  assert string.contains(send_support.content(found), "outcome unknown")
  assert string.contains(found.1, "\"state\":\"unknown\"")
  assert send_support.received(hub.sends) == []
}

pub fn a_lost_reply_is_unknown_and_the_next_card_says_so_test() -> Nil {
  use hub <- send_support.hub(Error(gateway.OtherStatus(500)))
  let context = hub.context
  let #(session, turn, card) = send_support.asked(context)
  assert send_support.answer(context, session, turn.id, card, "approve")
    == approved
  let turn = send_support.resume(context, session)
  let first = send_support.send(context, turn, "c1", send_support.arguments)
  assert string.contains(send_support.content(first), "outcome unknown")
  assert string.contains(first.1, "\"state\":\"unknown\"")
  assert send_support.send(context, turn, "c1", send_support.arguments) == first
  assert list.length(send_support.received(hub.sends)) == 1
  assert send_support.send(context, turn, "c2", send_support.arguments)
    == send_support.waiting
  let assert [second] = cards_after_wait(context, session, turn)
  assert second.earlier_calls == approval_api.OutcomeUnknown
}

pub fn twenty_same_calls_at_once_send_once_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn, card) = send_support.asked(context)
  assert send_support.answer(context, session, turn.id, card, "approve")
    == approved
  let turn = send_support.resume(context, session)
  let done = process.new_subject()
  list.each(list.repeat(Nil, 20), fn(_) {
    process.spawn(fn() {
      process.send(
        done,
        send_support.send(context, turn, "c1", send_support.arguments),
      )
    })
  })
  list.each(list.repeat(Nil, 20), fn(_) {
    let assert Ok(#(200, _)) = process.receive(done, within: 30_000)
  })
  assert list.length(send_support.received(hub.sends)) == 1
}

pub fn stop_ends_a_waiting_turn_and_refuses_the_answer_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn, card) = send_support.asked(context)
  let path = "/api/v1/sessions/" <> session <> "/turns/" <> turn.id <> "/stop"
  assert support.send(
      context,
      support.post(path, support.access_token, "s", []),
    )
    == #(200, "{\"state\":\"stopped\"}")
  assert send_support.answer(context, session, turn.id, card, "approve")
    == #(409, "{\"error\":\"turn_finished\"}")
  assert send_support.received(hub.sends) == []
}

pub fn a_message_to_a_waiting_turn_is_the_next_one_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, _, _) = send_support.asked(context)
  let path = "/api/v1/sessions/" <> session <> "/messages"
  let assert #(202, _) =
    support.send(
      context,
      support.post(path, support.access_token, "r-2", [
        #("text", json.string("later")),
      ]),
    )
  let assert Ok([_, sessions.Entry(turn: None, correction: None, ..)]) =
    sessions.read_session(context.turns, session_id: session)
  Nil
}

pub fn the_tool_is_granted_only_with_a_receiver_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let #(_, body) = support.open_and_claim(hub.context, support.fresh("send"))
  let offered = decode.at(["tools"], decode.list(decode.string))
  assert json.parse(body, offered)
    == Ok(["ask", "send", "schedule", "session_search"])
  let without = Context(..hub.context, send: None)
  let #(_, body) = support.open_and_claim(without, support.fresh("send"))
  assert json.parse(body, offered) == Ok(["ask", "schedule", "session_search"])
  let #(_, turn) = send_support.claimed(without)
  assert send_support.send(without, turn, "c1", send_support.arguments)
    == #(403, "{\"error\":\"tool_denied\"}")
}

pub fn a_browser_approves_only_with_its_form_key_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn, card) = send_support.asked(context)
  let browser = api_session_support.sign_in(context)
  let read =
    api_session_support.ask(browser, Get, "/api/v1/sessions/" <> session)
  let assert #(200, shown) = support.send(context, read)
  assert send_support.cards_of(shown) == [card]
  let request =
    send_support.answer_request(session, turn.id, card, "approve")
    |> api_session_support.with_cookie(browser.cookie)
  assert support.send(context, request)
    == #(403, "{\"error\":\"invalid_form_key\"}")
  assert support.states(context, session) == [sessions.Waiting]
  assert support.send(
      context,
      api_session_support.with_key(request, browser.form_key),
    )
    == approved
  assert support.states(context, session) == [sessions.Running]
}

/// The journal of a held call, as the engines write it: the next one marks the
/// start again, and nobody marks a started call twice.
pub fn a_call_held_after_its_start_mark_starts_again_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let #(_, turn) = send_support.claimed(hub.context)
  let record = fn(key, event) {
    support.call(hub.context, turn, turn.token, "events", key, [
      #("events", json.preprocessed_array([json.object(event)])),
    ]).0
  }
  let mark = fn(kind) {
    [#("kind", json.string(kind)), #("call_id", json.string("c1"))]
  }
  let call =
    json.object([
      #("id", json.string("c1")),
      #("name", json.string("send")),
      #("arguments", json.string(send_support.arguments)),
    ])
  assert record("j0", [
      #("kind", json.string("assistant")),
      #("text", json.string("")),
      #("tool_calls", json.preprocessed_array([call])),
    ])
    == 200
  assert record("j1", mark("started")) == 200
  assert record("j2", mark("started")) == 409
  assert record("j3", mark("held")) == 200
  assert record("j4", mark("started")) == 200
}

pub fn a_text_that_the_person_cannot_see_as_sent_is_refused_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn) = send_support.claimed(context)
  list.each(
    [
      "\u{202E}", "\u{E0041}", "\u{200B}", "\u{200D}", "\u{FE0F}", "\u{00AD}",
      "\u{3164}", "\u{E0080}",
    ],
    fn(mark) {
      let text = "{\"text\":\"pay " <> mark <> "100\"}"
      assert string.contains(
        send_support.content(send_support.send(context, turn, "c1", text)),
        "invisible",
      )
    },
  )
  assert send_support.cards(context, session) == []
  assert send_support.received(hub.sends) == []
}

pub fn a_call_id_too_long_for_a_key_is_refused_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(_, turn) = send_support.claimed(context)
  let reply =
    send_support.send(
      context,
      turn,
      string.repeat("x", 300),
      send_support.arguments,
    )
  assert reply == #(422, "{\"error\":\"invalid_body\"}")
}

pub fn a_person_over_their_limit_after_the_yes_sends_nothing_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let context = hub.context
  let #(session, turn, card) = send_support.asked(context)
  assert send_support.answer(context, session, turn.id, card, "approve")
    == approved
  let turn = send_support.resume(context, session)
  let limit = fn(micro) {
    let assert Ok(Nil) =
      usage.set_limit(
        usage.postgres(hub.db),
        account: "person/" <> people.local_user.id,
        period: hub_context.period,
        limit_micro: micro,
      )
  }
  let _ = limit(Some(0))
  let text =
    send_support.content(send_support.send(
      context,
      turn,
      "c1",
      send_support.arguments,
    ))
  let _ = limit(None)
  assert string.contains(text, "budget")
  assert send_support.received(hub.sends) == []
}
