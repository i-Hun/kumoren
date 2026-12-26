//// Programs hear of their turns (ADR-0067): from the end of a turn to a program
//// that speaks HTTP.

import api_keys
import gleam/bit_array
import gleam/crypto
import gleam/erlang/process
import gleam/http.{Delete, Put}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/company_people
import hub/context.{type Context, Context}
import hub/key_support
import hub/send_support
import hub/support.{type Turn}
import hub/webhook/post
import hub/webhook_support
import jobs
import mcp_plans
import people
import sessions
import storage
import webhooks
import wisp.{type Request}
import wisp/simulate

fn with_hub(hosts: String, run: fn(Context) -> Nil) -> Nil {
  use db <- support.with_database
  run(webhook_support.hub(db, hosts))
}

/// A key of the local user with an address, and the secret of its signatures.
fn listening(context: Context, url: String) -> #(api_keys.Created, String) {
  let key = key_support.key(context, people.local_user.id)
  let #(status, body) =
    support.send(context, webhook_support.turn_on(key.id, url))
  assert status == 200 as body
  #(key, support.text_of(body, "secret"))
}

fn complete(context: Context, turn: Turn) -> Nil {
  let assert Ok(sessions.Completed) =
    sessions.complete_turn(
      context.turns,
      turn_id: turn.id,
      claim_number: 1,
      answer: "The secret answer",
      private_draft: "",
    )
  Nil
}

pub fn a_program_hears_that_the_agent_has_finished_test() -> Nil {
  let got = process.new_subject()
  let host = webhook_support.program(got, 204)
  use context <- with_hub(host)
  let #(key, secret) = listening(context, "http://" <> host <> "/in")
  let turn = key_support.asked(context, key, "orders")
  assert webhook_support.told(context, key.id) == []
  complete(context, turn)

  let settings = webhook_support.settings(host)
  assert webhooks.deliver(context.db, settings, post.send, key.id <> "-1")
    == jobs.done
  let assert Ok(webhook_support.Got(headers:, body:)) =
    process.receive(got, within: 5000)
  assert string.contains(body, "\"type\":\"turn.done\"")
  assert string.contains(body, "\"conversation\":\"orders\"")
  assert string.contains(body, "\"turn_id\":\"" <> turn.id <> "\"")
  assert !string.contains(body, "secret answer")
  assert signed(headers, body, secret)

  // The program reads the answer and the list with its key.
  let shown = key_support.read(context, key, "sessions/orders").1
  assert string.contains(shown, "The secret answer")
  let path = "keys/" <> key.id <> "/notifications"
  let list = key_support.read(context, key, path).1
  assert string.contains(list, "\"delivery\":\"delivered\"")
  let last = key_support.read(context, key, path <> "?after=1").1
  assert string.contains(last, "\"notifications\":[]")
  key_support.revoke(context, key)
}

/// As a library of the standard checks it.
fn signed(
  headers: List(#(String, String)),
  body: String,
  secret: String,
) -> Bool {
  let assert "whsec_" <> encoded = secret
  let assert Ok(secret) = bit_array.base64_decode(encoded)
  let assert Ok(id) = list.key_find(headers, "webhook-id")
  let assert Ok(time) = list.key_find(headers, "webhook-timestamp")
  let assert Ok(signature) = list.key_find(headers, "webhook-signature")
  let mac =
    crypto.hmac(
      bit_array.from_string(id <> "." <> time <> "." <> body),
      crypto.Sha256,
      secret,
    )
  signature == "v1," <> bit_array.base64_encode(mac, True)
}

pub fn a_program_hears_of_a_failure_and_of_a_stop_test() -> Nil {
  use context <- with_hub("hooks.example.com")
  let #(key, _) = listening(context, webhook_support.url)
  let failed = key_support.asked(context, key, "orders")
  let assert Ok(_) =
    sessions.fail_turn(
      context.turns,
      turn_id: failed.id,
      claim_number: 1,
      code: "broken",
    )
  let stopped = key_support.asked(context, key, "invoices")
  // The local user names a session by its id.
  let session = key_support.full(key, "invoices")
  let assert Ok(sessions.StopAsked) =
    sessions.stop_turn(context.turns, session_id: session, turn_id: stopped.id)
  let assert Ok(_) =
    sessions.confirm_stop(context.turns, turn_id: stopped.id, claim_number: 1)
  assert webhook_support.told(context, key.id)
    == [
      #("turn.failed", "orders", failed.id),
      #("turn.stopped", "invoices", stopped.id),
    ]
  key_support.revoke(context, key)
}

pub fn a_program_hears_that_the_agent_waits_for_a_person_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let settings = webhook_support.settings("hooks.example.com")
  let context = Context(..hub.context, webhooks: Some(settings))
  support.drain(context)
  let #(key, _) = listening(context, webhook_support.url)
  let turn = key_support.asked(context, key, "orders")
  // An engine that only gives the turn back.
  assert send_support.wait(context, turn).0 == 200
  assert webhook_support.told(context, key.id) == []
  let turn = again(context, turn, key)
  assert send_support.send(context, turn, "c1", send_support.arguments)
    == send_support.waiting
  assert send_support.wait(context, turn).0 == 200
  assert webhook_support.told(context, key.id)
    == [#("turn.waiting", "orders", turn.id)]
  key_support.revoke(context, key)
}

/// A plan that looks again in a minute waits too, but for no person.
pub fn a_program_hears_nothing_of_a_plan_that_looks_again_test() -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let settings = webhook_support.settings("hooks.example.com")
  let context = Context(..hub.context, webhooks: Some(settings))
  support.drain(context)
  let #(key, _) = listening(context, webhook_support.url)
  let turn = key_support.asked(context, key, "orders")
  let text =
    "{\"tool\":\"ci/tests\",\"arguments\":{},\"while\":{\"/status\":[\"running\"]},\"minutes\":5,\"expect\":{\"/status\":\"good\"}}"
  let assert Ok(lines) = mcp_plans.read_lines(text)
  let turn_id = turn.id
  let assert Ok(Nil) =
    mcp_plans.keep_plan(context.db, turn_id:, list_id: "c1", lines:)
  let assert Ok(mcp_plans.Go(look:, ..)) =
    mcp_plans.next_line(context.db, turn_id:, list_id: "c1", number: 1, text:)
  let assert Ok(mcp_plans.Again) =
    mcp_plans.finish_line(
      context.db,
      turn_id:,
      list_id: "c1",
      number: 1,
      text:,
      look:,
      answer: mcp_plans.Answered("{\"status\":\"running\"}"),
    )
  assert send_support.wait(context, turn).0 == 200
  let #(_, shown) = support.read(context, key_support.full(key, "orders"))
  assert string.contains(shown, "\"looks_again_at\":\"")
  assert webhook_support.told(context, key.id) == []
  key_support.revoke(context, key)
}

/// The next engine of a turn that was given back.
fn again(context: Context, turn: Turn, key: api_keys.Created) -> Turn {
  let #(status, body) = support.claim(context, support.fresh("claim"))
  assert status == 200 as { body <> key.id }
  assert support.text_of(body, "turn_id") == turn.id
  support.Turn(..turn, token: support.text_of(body, "token"))
}

/// Her conversations have ids that the program does not know.
pub fn a_program_of_somebody_else_hears_the_name_that_it_gave_test() -> Nil {
  use context <- with_hub("hooks.example.com")
  let ann = company_people.someone(context.db, "Ann")
  let key = key_support.key(context, ann.id)
  let settings = webhook_support.settings("hooks.example.com")
  let assert Ok(_) =
    webhooks.turn_on(
      context.db,
      settings,
      owner: key.id,
      url: webhook_support.url,
    )
  let turn = key_support.asked(context, key, "orders")
  complete(context, turn)
  assert webhook_support.told(context, key.id)
    == [#("turn.done", "orders", turn.id)]
  key_support.revoke(context, key)
}

pub fn only_the_turns_of_a_key_are_told_test() -> Nil {
  use context <- with_hub("hooks.example.com")
  let #(key, _) = listening(context, webhook_support.url)
  let other = key_support.key(context, people.local_user.id)
  complete(context, support.claimed(context, support.fresh("own")))
  complete(context, key_support.asked(context, other, "orders"))
  assert webhook_support.told(context, key.id) == []
  assert webhook_support.told(context, other.id) == []
  list.each([key, other], key_support.revoke(context, _))
}

pub fn nobody_reads_or_changes_the_address_of_another_key_test() -> Nil {
  use context <- with_hub("hooks.example.com")
  let ann = company_people.someone(context.db, "Ann")
  let hers = key_support.key(context, ann.id)
  let mine = key_support.key(context, people.local_user.id)
  let unknown = key_support.problem("unknown_key", 404)
  let url = webhook_support.url
  assert support.send(context, webhook_support.turn_on(hers.id, url)) == unknown
  assert support.send(context, webhook_support.turn_off(hers.id)) == unknown
  assert support.send(context, webhook_support.read(hers.id)) == unknown
  assert key_support.read(context, mine, "keys/" <> hers.id <> "/notifications")
    == unknown
  // The program does not choose where it hears either.
  let path = "keys/" <> mine.id <> "/notifications"
  assert support.send(context, key_support.request(mine, Put, path))
    == key_support.problem("not_for_keys", 401)
  key_support.revoke(context, mine)
}

pub fn a_revoked_key_is_told_nothing_test() -> Nil {
  use context <- with_hub("hooks.example.com")
  let #(key, _) = listening(context, webhook_support.url)
  let turn = key_support.asked(context, key, "orders")
  assert support.send(context, revoke(key)).0 == 204
  complete(context, turn)
  assert webhook_support.told(context, key.id) == []
}

fn revoke(key: api_keys.Created) -> Request {
  simulate.request(Delete, "/api/v1/keys/" <> key.id)
  |> simulate.header("authorization", "Bearer " <> support.access_token)
}

/// The owner sets an address while the key is being revoked. The hub looks at the
/// key once more when the change is through.
pub fn a_key_that_is_revoked_meanwhile_gets_no_address_test() -> Nil {
  use context <- with_hub("hooks.example.com")
  use other <- support.with_database
  let key = key_support.key(context, people.local_user.id)
  let request = webhook_support.turn_on(key.id, webhook_support.url)
  let done = process.new_subject()
  let revoked = {
    use tx <- storage.transaction(other, on_failure: fn(_) { Nil })
    let assert Ok(Some(api_keys.RevokedNow)) =
      api_keys.revoke(tx, key_id: key.id)
    let assert Ok(Nil) = webhooks.turn_off(tx, owner: key.id)
    process.spawn(fn() { process.send(done, support.send(context, request)) })
    assert process.receive(done, within: 500) == Error(Nil)
    Ok(Nil)
  }
  assert revoked == Ok(Nil)
  assert process.receive(done, within: 5000)
    == Ok(key_support.problem("unknown_key", 404))
  assert webhooks.address(context.db, owner: key.id) == Ok(None)
}

/// A redirect would lead to a host that nobody listed.
pub fn a_redirect_is_not_followed_test() -> Nil {
  let got = process.new_subject()
  let host = webhook_support.program(got, 302)
  let request =
    webhooks.Request(url: "http://" <> host <> "/in", headers: [], body: "{}")
  assert post.send(request) == Error(webhooks.other_status(302))
  let assert Ok(_) = process.receive(got, within: 5000)
  assert process.receive(got, within: 200) == Error(Nil)
}

pub fn a_program_that_is_down_is_named_test() -> Nil {
  let request =
    webhooks.Request(url: "http://127.0.0.1:1/in", headers: [], body: "{}")
  assert post.send(request) == Error(webhooks.no_connection)
}
