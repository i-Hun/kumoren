//// Mattermost as a second surface of the personal agent, on a real PostgreSQL.

import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/company_people
import hub/context.{Context}
import hub/mattermost/poller
import hub/mattermost_support.{type Hub, type Person, Sent}
import hub/send_support
import hub/support
import mattermost
import people
import session_queue
import sessions
import trigger_wakes

pub fn an_unlinked_account_is_refused_and_opens_no_turn_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.person()
  let hello = mattermost_support.post(person, "hello")
  mattermost_support.pass(hub, person, [hello])
  let assert [reply] = mattermost_support.said(hub, person)
  assert string.contains(reply, "not linked")
  assert string.contains(reply, "/app/mattermost")
  assert mattermost_support.entries(hub, person) == []
  mattermost_support.pass(hub, person, [hello])
  assert mattermost_support.said(hub, person) == []
}

pub fn a_link_code_links_the_account_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.person()
  let assert Ok(code) = mattermost.issue_code(hub.store, person.id)
  mattermost_support.pass(hub, person, [
    mattermost_support.post(person, "Link " <> code),
  ])
  let assert [reply] = mattermost_support.said(hub, person)
  assert string.contains(reply, "linked")
  assert mattermost.person_of(hub.store, person.account) == Ok(Some(person.id))
  mattermost_support.pass(hub, person, [
    mattermost_support.post(person, "link " <> code),
  ])
  let assert [again] = mattermost_support.said(hub, person)
  assert string.contains(again, "expired")
  assert mattermost_support.entries(hub, person) == []
}

pub fn a_person_who_left_is_refused_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  let gone =
    mattermost_support.Hub(
      ..hub,
      context: Context(..hub.context, may_start: fn(_) {
        Error(people.PersonDisabled)
      }),
    )
  mattermost_support.pass(gone, person, [
    mattermost_support.post(person, "hello"),
  ])
  let assert [reply] = mattermost_support.said(gone, person)
  assert string.contains(reply, "access")
  assert mattermost_support.entries(hub, person) == []
}

/// With the real answer of `people`.
pub fn a_person_who_waits_for_approval_is_refused_test() -> Nil {
  use hub <- mattermost_support.hub
  let id = company_people.waiting(hub.db, "Ada").id
  let person = mattermost_support.Person(..mattermost_support.person(), id:)
  mattermost_support.link(hub, person.account, id)
  let background = people.background(people.postgres(hub.db), None)
  let context = Context(..hub.context, may_start: background.may_start)
  let hub = mattermost_support.Hub(..hub, context:)
  mattermost_support.pass(hub, person, [
    mattermost_support.post(person, "hello"),
  ])
  let assert [reply] = mattermost_support.said(hub, person)
  assert string.contains(reply, "access")
  assert mattermost_support.entries(hub, person) == []
}

pub fn a_message_opens_a_turn_of_the_person_and_gets_its_answer_once_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  let text = support.fresh("question")
  let question = mattermost_support.post(person, text)
  mattermost_support.pass(hub, person, [question])
  let assert [entry] = mattermost_support.entries(hub, person)
  assert entry.text == text
  assert mattermost_support.said(hub, person) == []
  mattermost_support.finish(hub, mattermost_support.claim(hub, text))
  mattermost_support.pass(hub, person, [question])
  let assert [result] = mattermost_support.said(hub, person)
  assert string.contains(result, "the answer")
  assert string.contains(result, "the draft")
  mattermost_support.pass(hub, person, [question])
  assert mattermost_support.said(hub, person) == []
  assert list.length(mattermost_support.entries(hub, person)) == 1
}

pub fn a_cancelled_post_needs_no_reply_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  let first = mattermost_support.post(person, "First")
  let second =
    mattermost.Post(
      ..mattermost_support.post(person, "Second"),
      create_at: first.create_at + 1,
    )
  mattermost_support.pass(hub, person, [first, second])
  let session = mattermost_support.session(hub, person)
  assert session_queue.cancel(hub.db, session, 2) == Ok(Nil)
  mattermost_support.pass(hub, person, [])
  let assert Ok(pending) = mattermost.pending(hub.store)
  assert !list.any(pending, fn(message) { message.post_id == second.id })
  assert list.any(pending, fn(message) { message.post_id == first.id })
  assert mattermost_support.said(hub, person) == []
}

pub fn a_crash_between_accept_and_store_opens_no_second_turn_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  let question = mattermost_support.post(person, support.fresh("question"))
  let assert Ok(_) =
    hub.context.accept_message(
      mattermost_support.session(hub, person),
      "mm-" <> question.id,
      question.message,
      person.id,
    )
  mattermost_support.pass(hub, person, [question])
  assert list.length(mattermost_support.entries(hub, person)) == 1
  assert mattermost.is_handled(hub.store, question.id) == Ok(True)
}

pub fn a_retryable_refusal_keeps_the_post_and_the_order_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  let busy =
    mattermost_support.Hub(
      ..hub,
      context: Context(..hub.context, accept_with_choice: fn(_, _, _, _, _) {
        Error(sessions.TryAgain)
      }),
    )
  let first = mattermost_support.post(person, "first")
  let second =
    mattermost.Post(
      ..mattermost_support.post(person, "second"),
      create_at: 9_000_000_000_001,
    )
  mattermost_support.pass(busy, person, [second, first])
  assert mattermost.is_handled(hub.store, first.id) == Ok(False)
  assert mattermost.cursor(hub.store, person.channel.id) == Ok(0)
  mattermost_support.pass(hub, person, [second, first])
  let entries = mattermost_support.entries(hub, person)
  assert list.map(entries, fn(entry) { entry.text }) == ["first", "second"]
}

pub fn a_final_refusal_is_answered_and_handled_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  let empty = mattermost_support.post(person, "")
  mattermost_support.pass(hub, person, [empty])
  let assert [_] = mattermost_support.said(hub, person)
  assert mattermost.is_handled(hub.store, empty.id) == Ok(True)
}

pub fn channels_that_others_see_are_never_read_or_written_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  let name = person.channel.name
  let channels =
    list.map(["O", "P", "G"], fn(kind) {
      mattermost.Channel(
        ..person.channel,
        id: support.fresh(kind),
        kind:,
        name:,
      )
    })
  let foreign =
    mattermost.Channel(
      ..person.channel,
      id: support.fresh("foreign"),
      name: person.account <> "__" <> "someone",
    )
  let channels = [foreign, ..channels]
  let posts =
    list.map(channels, fn(channel) {
      #(channel.id, mattermost_support.post(person, "secret"))
    })
  poller.pass(
    mattermost_support.with_mattermost(hub, channels, posts, fn(channel, text) {
      process.send(hub.sent, Sent(channel, text))
      Ok(Nil)
    }),
  )
  assert mattermost_support.drain(hub.reads) == []
  let ids = list.map(channels, fn(channel) { channel.id })
  assert list.filter(mattermost_support.drain(hub.sent), fn(sent) {
      list.contains(ids, sent.channel)
    })
    == []
  assert mattermost_support.entries(hub, person) == []
}

pub fn a_post_of_another_account_or_of_the_system_is_ignored_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  let posts = [
    mattermost.Post(
      ..mattermost_support.post(person, "mine"),
      user_id: mattermost_support.bot,
    ),
    mattermost.Post(
      ..mattermost_support.post(person, "other"),
      user_id: "somebody",
    ),
    mattermost.Post(
      ..mattermost_support.post(person, "joined"),
      kind: "system_join_channel",
    ),
    mattermost.Post(..mattermost_support.post(person, "removed"), delete_at: 5),
  ]
  mattermost_support.pass(hub, person, posts)
  assert mattermost_support.said(hub, person) == []
  assert mattermost_support.entries(hub, person) == []
}

pub fn a_result_that_was_not_posted_is_posted_later_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  let text = support.fresh("question")
  let question = mattermost_support.post(person, text)
  mattermost_support.pass(hub, person, [question])
  mattermost_support.finish(hub, mattermost_support.claim(hub, text))
  poller.pass(
    mattermost_support.with_mattermost(hub, [person.channel], [], fn(_, _) {
      Error(mattermost.refused(500))
    }),
  )
  mattermost_support.pass(hub, person, [])
  assert list.length(mattermost_support.said(hub, person)) == 1
}

pub fn a_result_is_not_delivered_after_unlink_or_relink_test() -> Nil {
  use hub <- mattermost_support.hub
  let unlinked = mattermost_support.linked(hub)
  let relinked = mattermost_support.linked(hub)
  let first = support.fresh("question")
  let second = support.fresh("question")
  mattermost_support.pass(hub, unlinked, [
    mattermost_support.post(unlinked, first),
  ])
  mattermost_support.pass(hub, relinked, [
    mattermost_support.post(relinked, second),
  ])
  [first, second]
  |> list.map(mattermost_support.claim(hub, _))
  |> list.each(mattermost_support.finish(hub, _))
  let assert Ok(Nil) = mattermost.unlink(hub.store, unlinked.id)
  mattermost_support.link(hub, relinked.account, support.fresh("other"))
  mattermost_support.pass(hub, unlinked, [])
  assert mattermost_support.said(hub, unlinked) == []
  // Linking back brings nothing: the result was dropped.
  mattermost_support.link(hub, unlinked.account, unlinked.id)
  mattermost_support.link(hub, relinked.account, relinked.id)
  mattermost_support.pass(hub, unlinked, [])
  mattermost_support.pass(hub, relinked, [])
  assert mattermost_support.said(hub, unlinked) == []
  assert mattermost_support.said(hub, relinked) == []
}

pub fn a_stop_in_chat_cancels_the_wake_of_that_conversation_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  let post = mattermost_support.post(person, support.fresh("question"))
  mattermost_support.pass(hub, person, [post])
  let session = mattermost_support.session(hub, person)
  let id = support.fresh("wake")
  let assert Ok(Nil) =
    trigger_wakes.add(hub.db, id, person.id, session, person.id, 1, "")
  mattermost_support.pass(hub, person, [mattermost_support.post(person, "stop")])
  assert support.states(hub.context, session) == [sessions.Stopped]
  assert trigger_wakes.fire(hub.db, id, "late") == Ok(None)
}

pub fn a_stopped_turn_is_reported_test() -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  let text = support.fresh("question")
  mattermost_support.pass(hub, person, [mattermost_support.post(person, text)])
  let turn = mattermost_support.claim(hub, text)
  let assert Ok(_) =
    sessions.fail_turn(
      hub.context.turns,
      turn_id: turn.id,
      claim_number: 1,
      code: "model_down",
    )
  mattermost_support.pass(hub, person, [])
  assert mattermost_support.said(hub, person) == ["failed: model_down"]
}

/// A turn that waits, and the card that the bot showed with its code.
fn asked(hub: Hub) -> #(Person, support.Turn, String) {
  let person = mattermost_support.linked(hub)
  let text = support.fresh("question")
  mattermost_support.pass(hub, person, [mattermost_support.post(person, text)])
  let turn = mattermost_support.claim(hub, text)
  let assert #(200, _) =
    send_support.send(hub.context, turn, "c1", send_support.arguments)
  let assert #(200, _) = send_support.wait(hub.context, turn)
  mattermost_support.pass(hub, person, [])
  let assert [card] = mattermost_support.said(hub, person)
  assert string.contains(card, send_support.arguments)
  let assert Ok(#(_, rest)) = string.split_once(card, "`approve ")
  let assert Ok(#(code, _)) = string.split_once(rest, "`")
  assert string.length(code) >= 13
  // Once for each question.
  mattermost_support.pass(hub, person, [])
  assert mattermost_support.said(hub, person) == []
  #(person, turn, code)
}

pub fn the_answer_from_mattermost_is_the_record_that_the_web_sees_test() -> Nil {
  use hub <- mattermost_support.hub
  let #(person, turn, code) = asked(hub)
  let card = mattermost_support.open_card(hub, turn.id)
  mattermost_support.pass(hub, person, [
    mattermost_support.post(person, "approve " <> code),
  ])
  assert mattermost_support.said(hub, person) == ["Approved."]
  assert mattermost_support.answer_web(
      hub,
      person.id,
      mattermost_support.session(hub, person),
      turn.id,
      card,
      "deny",
    )
    == #(409, "{\"error\":\"approval_closed\"}")
  mattermost_support.pass(hub, person, [
    mattermost_support.post(person, "approve " <> code),
  ])
  let assert [again] = mattermost_support.said(hub, person)
  assert string.contains(again, "already answered")
  assert mattermost_support.entries(hub, person) |> list.length == 1
}

pub fn the_web_answers_first_and_mattermost_is_too_late_test() -> Nil {
  use hub <- mattermost_support.hub
  let #(person, turn, code) = asked(hub)
  let card = mattermost_support.open_card(hub, turn.id)
  assert mattermost_support.answer_web(
      hub,
      person.id,
      mattermost_support.session(hub, person),
      turn.id,
      card,
      "deny",
    )
    == #(200, "{\"state\":\"denied\",\"replayed\":false}")
  mattermost_support.pass(hub, person, [
    mattermost_support.post(person, "approve " <> code),
  ])
  let assert [late] = mattermost_support.said(hub, person)
  assert string.contains(late, "already answered")
}

pub fn only_the_account_that_got_the_card_answers_it_test() -> Nil {
  use hub <- mattermost_support.hub
  let #(person, turn, code) = asked(hub)
  let other = mattermost_support.linked(hub)
  mattermost_support.pass(hub, other, [
    mattermost_support.post(other, "approve " <> code),
  ])
  assert mattermost_support.said(hub, other) == ["No such confirmation."]
  // The account now belongs to another person.
  mattermost_support.link(hub, person.account, support.fresh("other"))
  mattermost_support.pass(hub, person, [
    mattermost_support.post(person, "approve " <> code),
  ])
  assert mattermost_support.said(hub, person) == ["No such confirmation."]
  let _ = mattermost_support.open_card(hub, turn.id)
  Nil
}
