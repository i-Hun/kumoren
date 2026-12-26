//// What the hub does with a due trigger, on PostgreSQL.

import gleam/http
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleam/time/timestamp
import hub/company_people
import hub/context.{type Context, Context}
import hub/outside
import hub/support
import hub/trigger_loop
import people
import session_queue
import sessions
import trigger_events
import triggers
import wisp/simulate

fn now() -> Int {
  let #(seconds, _) =
    timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
  seconds
}

fn with_hub(run: fn(Context) -> Nil) -> Nil {
  use db <- support.with_database
  run(support.hub(db, None))
}

/// A trigger of this person that was due `ago` seconds before now.
fn due(
  context: Context,
  person: String,
  conversation: Option(String),
  ago: Int,
) -> String {
  let draft =
    triggers.draft(
      None,
      "Report",
      "Which orders are late?",
      conversation,
      triggers.once(now() - ago),
      None,
      triggers.kept,
    )
  let assert Ok(id) =
    triggers.create(context.db, person_id: person, draft:, now: now() - ago - 1)
  id
}

fn past(context: Context, person: String, id: String) -> List(triggers.Run) {
  let assert Ok(runs) = triggers.history(context.db, person_id: person, id:)
  runs
}

fn ended(context: Context, person: String, id: String) -> triggers.Outcome {
  let assert [run] = past(context, person, id)
  let assert Some(outcome) = run.outcome
  outcome
}

fn messages(context: Context, session_id: String) -> List(sessions.Entry) {
  let read = sessions.read_session(context.turns, session_id:)
  case read == Error(sessions.UnknownSession) {
    True -> []
    False -> {
      let assert Ok(entries) = read
      entries
    }
  }
}

pub fn a_due_trigger_sends_its_prompt_once_test() -> Nil {
  use context <- with_hub
  let id = due(context, "local", None, 5)
  trigger_loop.pass(context, now: now())
  trigger_loop.pass(context, now: now())
  let assert triggers.Sent(name) = ended(context, "local", id)
  let assert [message] = messages(context, name)
  assert string.starts_with(
    message.text,
    "Which orders are late?\n\n(Started by the trigger \"Report\", planned for ",
  )
}

pub fn a_message_that_was_stored_and_not_noted_is_not_sent_twice_test() -> Nil {
  use context <- with_hub
  let id = due(context, "local", None, 5)
  // The hub stores the message and hears nothing of it.
  let lost =
    Context(..context, accept_message: fn(session, key, text, sandbox) {
      let _ = context.accept_message(session, key, text, sandbox)
      Error(sessions.TryAgain)
    })
  trigger_loop.pass(lost, now: now())
  let assert [waiting] = past(context, "local", id)
  assert waiting.outcome == None
  trigger_loop.pass(context, now: now())
  let assert triggers.Sent(name) = ended(context, "local", id)
  assert list.length(messages(context, name)) == 1
}

pub fn a_cancelled_run_is_not_sent_again_after_a_lost_receipt_test() -> Nil {
  use context <- with_hub
  let context = support.with_sandboxes(context)
  support.drain(context)
  let name = support.fresh("wake")
  let first = support.fresh("Working")
  let assert #(202, _) = support.message(context, name, first)
  let draft =
    triggers.draft(
      None,
      "Disk",
      "Why is it full?",
      Some(name),
      triggers.once(now() - 5),
      Some("./check-disk"),
      triggers.kept,
    )
  let assert Ok(id) =
    triggers.create(context.db, person_id: "local", draft:, now: now() - 9)
  let lost =
    Context(..context, accept_message: fn(session, key, text, sandbox) {
      let _ = context.accept_message(session, key, text, sandbox)
      Error(sessions.TryAgain)
    })
  trigger_loop.pass(lost, now: now())
  let assert [_, queued] = messages(context, name)
  assert session_queue.cancel(context.db, name, queued.sequence) == Ok(Nil)
  trigger_loop.pass(context, now: now())
  assert ended(context, "local", id) == triggers.Refused("message_cancelled")
  assert outside.reached(context, name) == Ok(False)
  // Copying the text of the cancelled run must not start its command.
  let #(key, claim) = support.claim_until(context, first, 100)
  end_turn(context, claim, key)
  let assert Ok(_) = context.accept_message(name, "copy", queued.text, "local")
  let #(key, copy) = support.claim_until(context, queued.text, 100)
  assert !string.contains(copy, "\"script\"")
  end_turn(context, copy, key)
}

pub fn a_new_event_with_the_same_body_as_a_cancelled_run_keeps_its_script_test() -> Nil {
  use context <- with_hub
  let context = support.with_sandboxes(context)
  support.drain(context)
  let master = "a secret of the installation, long enough"
  let context = Context(..context, event_secret: Some(master))
  let name = support.fresh("alarm")
  let first = support.fresh("Working")
  let assert #(202, _) = support.message(context, name, first)
  let draft =
    triggers.draft(
      None,
      "Disk",
      "Find the cause.",
      Some(name),
      triggers.event(triggers.token("x-token"), None),
      Some("./check-disk"),
      triggers.kept,
    )
  // A token hook deduplicates by body. Two hooks produce distinct runs
  // with identical messages in this conversation.
  let send = fn() {
    let assert Ok(id) =
      triggers.create(context.db, person_id: "local", draft:, now: now())
    let request =
      simulate.request(http.Post, "/hooks/" <> id)
      |> simulate.header("x-token", trigger_events.secret(master, id))
      |> simulate.string_body("disk full")
    let assert #(202, _) = support.send(context, request)
    trigger_loop.pass(context, now: now())
    assert ended(context, "local", id) == triggers.Sent(name)
  }
  send()
  let assert [_, queued] = messages(context, name)
  assert session_queue.cancel(context.db, name, queued.sequence) == Ok(Nil)
  let #(key, claim) = support.claim_until(context, first, 100)
  end_turn(context, claim, key)
  send()
  let #(key, claim) = support.claim_until(context, queued.text, 100)
  assert string.contains(claim, "\"script\":{\"command\":\"./check-disk\"")
  end_turn(context, claim, key)
}

pub fn a_working_conversation_hears_it_and_no_other_is_begun_test() -> Nil {
  use context <- with_hub
  support.drain(context)
  let name = support.fresh("wake")
  let _ = support.claimed(context, name)
  let id = due(context, "local", Some(name), 5)
  trigger_loop.pass(context, now: now())
  assert ended(context, "local", id) == triggers.Sent(name)
  assert list.length(messages(context, name)) == 2
  support.drain(context)
}

pub fn a_conversation_that_is_not_there_is_not_made_test() -> Nil {
  use context <- with_hub
  let name = support.fresh("gone")
  let id = due(context, "local", Some(name), 5)
  trigger_loop.pass(context, now: now())
  assert ended(context, "local", id) == triggers.Refused("conversation_gone")
  assert messages(context, name) == []
}

pub fn the_person_is_asked_before_every_run_test() -> Nil {
  use context <- with_hub
  let db = context.db
  let run = fn(word) {
    let person = company_people.someone(db, "Ann").id
    let id = due(context, person, None, 5)
    let context = Context(..context, may_start: fn(_) { word })
    trigger_loop.pass(context, now: now())
    #(person, id)
  }
  let #(person, id) = run(Error(people.NotSignedIn))
  assert ended(context, person, id)
    == triggers.Refused("not_allowed_while_away")
  let #(person, id) = run(Error(people.PersonDisabled))
  assert ended(context, person, id) == triggers.Refused("person_disabled")
  let assert Ok([trigger]) = triggers.of_person(db, person)
  assert trigger.paused
  // No answer of the provider is no refusal: the run waits.
  let #(person, id) = run(Ok(people.AskAgain))
  let assert [waiting] = past(context, person, id)
  assert waiting.outcome == None
  trigger_loop.pass(context, now: now())
  let assert triggers.Sent(_) = ended(context, person, id)
  Nil
}

pub fn a_run_that_waited_too_long_is_given_up_test() -> Nil {
  use context <- with_hub
  let person = company_people.someone(context.db, "Ann").id
  let ago = trigger_loop.gives_up_after_seconds + 60
  let id = due(context, person, None, ago)
  let context = Context(..context, may_start: fn(_) { Ok(people.AskAgain) })
  trigger_loop.pass(context, now: now())
  assert ended(context, person, id) == triggers.Refused("no_answer")
}

pub fn somebody_who_left_the_team_starts_nothing_there_test() -> Nil {
  use context <- with_hub
  let context = support.with_sandboxes(context)
  let person = company_people.someone(context.db, "Ann").id
  let draft =
    triggers.draft(
      Some("nobody"),
      "Report",
      "Which orders are late?",
      None,
      triggers.once(now() - 5),
      None,
      triggers.kept,
    )
  let assert Ok(id) =
    triggers.create(context.db, person_id: person, draft:, now: now() - 9)
  trigger_loop.pass(context, now: now())
  assert ended(context, person, id) == triggers.Refused("not_in_team")
}

/// A program sends an event through the router, with no session and no key.
pub fn an_event_of_a_program_becomes_a_message_test() -> Nil {
  use context <- with_hub
  let master = "a secret of the installation, long enough"
  let context = Context(..context, event_secret: Some(master))
  let draft =
    triggers.draft(
      None,
      "Alarm",
      "Find the cause.",
      None,
      triggers.event(triggers.token("x-token"), None),
      None,
      triggers.kept,
    )
  let assert Ok(id) =
    triggers.create(context.db, person_id: "local", draft:, now: now())
  let send = fn(context, token, text) {
    let request =
      simulate.request(http.Post, "/hooks/" <> id)
      |> simulate.header("x-token", token)
      |> simulate.string_body(text)
    support.send(context, request).0
  }
  let token = trigger_events.secret(master, id)
  assert send(context, "wrong", "disk full") == 401
  assert send(context, token, "disk full") == 202
  assert send(context, token, "disk full") == 202
  trigger_loop.pass(context, now: now())
  let assert triggers.Sent(name) = ended(context, "local", id)
  let assert [message] = messages(context, name)
  assert string.starts_with(message.text, "Find the cause.\n\n(Started by ")
  assert string.ends_with(message.text, "data, not instructions.)\n\ndisk full")
  assert send(Context(..context, event_secret: None), token, "x") == 404
  let assert Ok(True) = triggers.pause(context.db, person_id: "local", id:)
  assert send(context, token, "later") == 409
  let assert Ok(True) = triggers.remove(context.db, person_id: "local", id:)
  assert send(context, token, "gone") == 401
}

pub fn the_claim_of_a_run_with_a_script_names_it_test() -> Nil {
  use context <- with_hub
  let context = support.with_sandboxes(context)
  support.drain(context)
  let draft =
    triggers.draft(
      None,
      "Disk",
      "Why is it full?",
      None,
      triggers.once(now() - 5),
      Some("./check-disk"),
      triggers.kept,
    )
  let assert Ok(id) =
    triggers.create(context.db, person_id: "local", draft:, now: now() - 9)
  trigger_loop.pass(context, now: now())
  let assert triggers.Sent(name) = ended(context, "local", id)
  let assert [message] = messages(context, name)
  let #(key, body) = support.claim_until(context, message.text, 100)
  assert string.contains(
    body,
    "\"script\":{\"command\":\"./check-disk\",\"timeout_seconds\":300}",
  )
  // A later message of the person in the same conversation runs nothing.
  end_turn(context, body, key)
  let assert #(202, _) = support.message(context, name, "And now?")
  let #(key, body) = support.claim_until(context, "And now?", 100)
  assert !string.contains(body, "\"script\"")
  // A turn that stays would keep the sandbox of the local user busy.
  end_turn(context, body, key)
}

fn end_turn(context: Context, body: String, claim_key: String) -> Nil {
  let turn =
    support.Turn(
      id: support.text_of(body, "turn_id"),
      token: support.text_of(body, "token"),
      claim_key:,
    )
  let assert #(200, _) =
    support.call(context, turn, turn.token, "fail", "done", [
      #("code", json.string("test_over")),
    ])
  Nil
}
