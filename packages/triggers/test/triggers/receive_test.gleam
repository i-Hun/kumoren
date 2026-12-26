import gleam/bit_array
import gleam/crypto
import gleam/int
import gleam/option.{None, Some}
import gleam/string
import triggers/domain
import triggers/receive/handler.{type Hook, Event, Hook, Store}

const master = "a secret of the installation, long enough"

const salt = "t1"

fn store(hook: Hook) -> handler.Store(String) {
  Store(find: fn(_) { Ok(Some(hook)) }, add: fn(_, _, _, _) { Ok(True) })
}

fn hook(check: domain.Check) -> Hook {
  Hook(check:, only: None, salt:, paused: False, waiting: 0)
}

fn send(
  hook: Hook,
  headers: List(#(String, String)),
  body: String,
) -> Result(handler.Received, handler.NotReceived(String)) {
  let event = Event("t1", headers, <<body:utf8>>)
  handler.handle(store(hook), master, event, now: 1000)
}

/// The headers that a program with a library of Standard Webhooks sends.
fn standard(id: String, time: Int, body: String) -> List(#(String, String)) {
  let assert "whsec_" <> encoded = handler.secret(master, salt)
  let assert Ok(key) = bit_array.base64_decode(encoded)
  let time = int.to_string(time)
  let signature =
    <<id:utf8, ".":utf8, time:utf8, ".":utf8, body:utf8>>
    |> crypto.hmac(crypto.Sha256, key)
    |> bit_array.base64_encode(True)
  [
    #("webhook-id", id),
    #("webhook-timestamp", time),
    #("webhook-signature", "v1,other v1," <> signature),
  ]
}

pub fn a_signed_event_of_now_is_taken_test() -> Nil {
  let hook = hook(domain.Standard)
  assert send(hook, standard("m1", 900, "body"), "body") == Ok(handler.Accepted)
  // Another body, a time too far away and no signature at all.
  assert send(hook, standard("m1", 900, "body"), "other")
    == Error(handler.Unauthorized)
  assert send(hook, standard("m1", 600, "body"), "body")
    == Error(handler.Unauthorized)
  assert send(hook, [], "body") == Error(handler.Unauthorized)
}

pub fn a_signature_of_the_body_is_taken_with_or_without_its_word_test() -> Nil {
  let hook = hook(domain.Signed("x-signature"))
  let signature =
    <<"body":utf8>>
    |> crypto.hmac(crypto.Sha256, <<handler.secret(master, salt):utf8>>)
    |> bit_array.base16_encode
  assert send(hook, [#("x-signature", signature)], "body")
    == Ok(handler.Accepted)
  assert send(
      hook,
      [#("x-signature", "sha256=" <> string.lowercase(signature))],
      "body",
    )
    == Ok(handler.Accepted)
  assert send(hook, [#("x-signature", signature)], "body!")
    == Error(handler.Unauthorized)
}

pub fn the_secret_itself_is_taken_in_its_header_test() -> Nil {
  let hook = hook(domain.Token("x-token"))
  let token = handler.secret(master, salt)
  assert send(hook, [#("x-token", token)], "body") == Ok(handler.Accepted)
  assert send(hook, [#("x-token", handler.secret(master, "t2"))], "body")
    == Error(handler.Unauthorized)
  assert send(hook, [#("other", token)], "body") == Error(handler.Unauthorized)
}

pub fn what_passes_the_check_may_still_be_refused_test() -> Nil {
  let hook = hook(domain.Token("x-token"))
  let headers = [#("x-token", handler.secret(master, salt))]
  assert send(Hook(..hook, paused: True), headers, "body")
    == Error(handler.TriggerPaused)
  assert send(Hook(..hook, waiting: handler.waiting_limit), headers, "body")
    == Error(handler.TooMany)
  assert send(hook, headers, "a\u{0}b") == Error(handler.NotText)
  let event = Event("t1", headers, <<255>>)
  assert handler.handle(store(hook), master, event, now: 1)
    == Error(handler.NotText)
  let nobody = Store(..store(hook), find: fn(_) { Ok(None) })
  assert handler.handle(nobody, master, event, now: 1)
    == Error(handler.Unauthorized)
}

/// A pull request that was opened or given new commits, and nothing else of it.
fn reviews() -> Hook {
  let only = domain.Only("pull.action", ["opened", "synchronize"])
  Hook(..hook(domain.Token("x-token")), only: Some(only))
}

fn narrowed(
  body: String,
) -> Result(handler.Received, handler.NotReceived(String)) {
  let token = handler.secret(master, salt)
  send(reviews(), [#("x-token", token)], body)
}

pub fn a_narrowed_trigger_takes_only_the_events_with_its_values_test() -> Nil {
  assert narrowed("{\"pull\":{\"action\":\"opened\"}}") == Ok(handler.Accepted)
  assert narrowed("{\"pull\":{\"action\":\"closed\"}}") == Ok(handler.Ignored)
  // Another event of the same program has no such field.
  assert narrowed("{\"action\":\"opened\"}") == Ok(handler.Ignored)
  assert narrowed("{\"pull\":\"opened\"}") == Ok(handler.Ignored)
  assert narrowed("action=opened") == Error(handler.NotJson)
}

pub fn a_filter_reads_numbers_and_truth_values_as_json_writes_them_test() -> Nil {
  let token = handler.secret(master, salt)
  let of = fn(field, value, body) {
    let only = Some(domain.Only(field, [value]))
    let hook = Hook(..hook(domain.Token("x-token")), only:)
    send(hook, [#("x-token", token)], body)
  }
  assert of("n", "7", "{\"n\":7}") == Ok(handler.Accepted)
  assert of("draft", "false", "{\"draft\":false}") == Ok(handler.Accepted)
  assert of("draft", "false", "{\"draft\":true}") == Ok(handler.Ignored)
}

pub fn an_event_that_is_left_out_needs_the_secret_all_the_same_test() -> Nil {
  assert send(reviews(), [#("x-token", "guess")], "{}")
    == Error(handler.Unauthorized)
}
