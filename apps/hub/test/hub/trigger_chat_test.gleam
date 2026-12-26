//// The result of a run of a trigger in the chat of its person, on PostgreSQL.

import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleam/time/timestamp
import hub/context.{type Context}
import hub/mattermost/poller
import hub/mattermost_support.{type Hub, type Person, Sent}
import hub/support
import hub/trigger_loop
import mattermost
import session_queue
import sessions
import triggers

fn now() -> Int {
  let #(seconds, _) =
    timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
  seconds
}

/// A person who wrote to the bot, so their chat is known.
fn with_chat(run: fn(Hub, Person) -> Nil) -> Nil {
  use hub <- mattermost_support.hub
  let person = mattermost_support.linked(hub)
  mattermost_support.pass(hub, person, [
    mattermost_support.post(person, "/start"),
  ])
  let _ = mattermost_support.said(hub, person)
  run(hub, person)
}

/// A context with the chat, where every send does what `send` says.
fn context(
  hub: Hub,
  person: Person,
  send: fn(String, String) -> Result(Nil, mattermost.ApiFailure),
) -> Context {
  mattermost_support.with_mattermost(hub, [person.channel], [], send)
}

fn working(hub: Hub, person: Person) -> Context {
  context(hub, person, fn(channel, text) {
    process.send(hub.sent, Sent(channel, text))
    Ok(Nil)
  })
}

/// Makes a trigger that is due and starts its run; the text of the run is new.
fn run(hub: Hub, person: Person, report: triggers.Report) -> #(String, String) {
  run_in(hub, person, report, None)
}

fn run_in(
  hub: Hub,
  person: Person,
  report: triggers.Report,
  conversation: option.Option(String),
) -> #(String, String) {
  let prompt = support.fresh("what is new")
  let draft =
    triggers.draft(
      None,
      "Morning report",
      prompt,
      conversation,
      triggers.once(now() - 5),
      None,
      report,
    )
  let assert Ok(id) =
    triggers.create(
      hub.context.db,
      person_id: person.id,
      draft:,
      now: now() - 9,
    )
  trigger_loop.pass(working(hub, person), now: now())
  let assert [past] = history(hub, person, id)
  let assert Some(triggers.Sent(conversation)) = past.outcome
  #(id, conversation)
}

fn history(hub: Hub, person: Person, id: String) -> List(triggers.Run) {
  let assert Ok(runs) =
    triggers.history(hub.context.db, person_id: person.id, id:)
  runs
}

fn delivery(
  hub: Hub,
  person: Person,
  id: String,
) -> option.Option(triggers.Delivery) {
  let assert [past] = history(hub, person, id)
  past.delivery
}

/// The message of the run in this conversation.
fn entry(hub: Hub, person: Person, conversation: String) -> sessions.Entry {
  let assert Ok(session_id) =
    trigger_loop.heard_in(hub.context, person.id, None, conversation)
  let assert Ok([entry]) = sessions.read_session(hub.context.turns, session_id:)
  entry
}

/// The engine answers the run of this conversation.
fn answer(hub: Hub, person: Person, conversation: String, text: String) -> Nil {
  let entry = entry(hub, person, conversation)
  let turn = mattermost_support.claim(hub, entry.text)
  let assert Ok(_) =
    sessions.complete_turn(
      hub.context.turns,
      turn_id: turn.id,
      claim_number: 1,
      answer: "{\"text\":\"" <> text <> "\"}",
      private_draft: "",
    )
  Nil
}

pub fn the_result_of_a_run_goes_to_the_chat_once_test() -> Nil {
  use hub, person <- with_chat
  let #(id, conversation) = run(hub, person, triggers.chat)
  assert delivery(hub, person, id) == Some(triggers.Pending(""))
  answer(hub, person, conversation, "two orders are late")
  poller.pass(working(hub, person))
  poller.pass(working(hub, person))
  let assert [said] = mattermost_support.said(hub, person)
  assert string.contains(said, "Morning report")
  assert string.contains(said, "two orders are late")
  assert delivery(hub, person, id) == Some(triggers.Delivered)
}

pub fn cancelling_a_queued_run_ends_its_chat_delivery_test() -> Nil {
  use hub, person <- with_chat
  let session = mattermost_support.session(hub, person)
  let assert Ok(_) =
    hub.context.accept_message(session, "first", "Working", person.id)
  let #(id, _) = run_in(hub, person, triggers.chat, Some("mattermost"))
  let assert [_, queued] = mattermost_support.entries(hub, person)
  assert delivery(hub, person, id) == Some(triggers.Pending(""))
  assert session_queue.cancel(hub.db, session, queued.sequence) == Ok(Nil)
  poller.pass(working(hub, person))
  assert mattermost_support.said(hub, person) == []
  let assert Ok(pending) = mattermost.pending(hub.store)
  assert !list.any(pending, fn(post) {
    post.session_id == session && post.sequence == queued.sequence
  })
  assert delivery(hub, person, id) == Some(triggers.Failed("message_cancelled"))
}

pub fn a_run_with_nothing_to_report_says_nothing_test() -> Nil {
  use hub, person <- with_chat
  let #(id, conversation) = run(hub, person, triggers.chat_if_news)
  let entry = entry(hub, person, conversation)
  assert string.contains(entry.text, "NOTHING TO REPORT")
  answer(hub, person, conversation, "Nothing to report.")
  poller.pass(working(hub, person))
  assert mattermost_support.said(hub, person) == []
  assert delivery(hub, person, id) == Some(triggers.Silent)
}

pub fn news_is_sent_by_a_run_that_may_be_quiet_test() -> Nil {
  use hub, person <- with_chat
  let #(id, conversation) = run(hub, person, triggers.chat_if_news)
  answer(hub, person, conversation, "one order is late")
  poller.pass(working(hub, person))
  assert list.length(mattermost_support.said(hub, person)) == 1
  assert delivery(hub, person, id) == Some(triggers.Delivered)
}

pub fn the_person_sees_a_send_that_failed_test() -> Nil {
  use hub, person <- with_chat
  let #(id, conversation) = run(hub, person, triggers.chat)
  answer(hub, person, conversation, "late")
  poller.pass(context(hub, person, fn(_, _) { Error(mattermost.refused(500)) }))
  assert delivery(hub, person, id) == Some(triggers.Pending("not_sent"))
  // It is sent again.
  poller.pass(working(hub, person))
  assert list.length(mattermost_support.said(hub, person)) == 1
  assert delivery(hub, person, id) == Some(triggers.Delivered)
}

pub fn a_result_of_a_person_who_unlinked_is_not_sent_test() -> Nil {
  use hub, person <- with_chat
  let #(id, conversation) = run(hub, person, triggers.chat)
  answer(hub, person, conversation, "late")
  let assert Ok(Nil) = mattermost.unlink(hub.store, person.id)
  poller.pass(working(hub, person))
  assert mattermost_support.said(hub, person) == []
  assert delivery(hub, person, id) == Some(triggers.Failed("chat_not_linked"))
}
