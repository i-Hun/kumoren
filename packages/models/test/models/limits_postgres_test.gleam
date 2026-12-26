//// The shares that the admission check names reach the reservation, and a full
//// cap refuses before the request is sent.

import envoy
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import models
import models/ports
import pog
import storage
import usage

fn fresh(prefix: String) -> String {
  prefix <> "-" <> int.to_string(int.random(1_000_000_000))
}

/// The lock refuses the send and the release cannot be made: the answer is still
/// the refusal of the lock, and the failure is heard.
pub fn a_hold_that_stays_is_heard_and_changes_no_answer_test() -> Nil {
  let db = database()
  let unreturned = process.new_subject()
  let denied = ports.AdmissionDenied("turn_stopped")
  let meter =
    models.guarded_meter(
      db,
      fn(_) { Error(denied) },
      fn(_) { Ok([]) },
      fn(_) { Ok(Nil) },
      fn(_) { Nil },
      process.send(unreturned, _),
    )
  assert meter.mark_sent(fresh("r"), None) == Error(denied)
  assert process.receive(unreturned, 0) == Ok("UnknownRequest")
}

/// The claim is lost after the reservation, and the new owner of the turn asks
/// with the same request id. It sends under the next one.
pub fn a_new_owner_passes_the_released_request_id_test() -> Nil {
  let db = database()
  let store = usage.postgres(db)
  let account = fresh("a")
  let assert Ok(Nil) =
    usage.set_budget(store, account:, period: "all", limit_micro: 1_000_000_000)
  let meter = fn(lock: fn(pog.Connection) -> Result(Nil, ports.MeterError)) {
    models.guarded_meter(
      db,
      lock,
      fn(_) { Ok([]) },
      fn(_) { Ok(Nil) },
      fn(_) { Nil },
      fn(_) { Nil },
    )
  }
  // The reservation passes, the permission to send does not.
  let locks = process.new_subject()
  process.send(locks, Ok(Nil))
  process.send(locks, Error(ports.AdmissionDenied("claim_lost")))
  let lost =
    meter(fn(_) {
      let assert Ok(next) = process.receive(locks, 0)
      next
    })
  let sends = process.new_subject()
  let #(id, turn_id) = #(fresh("r"), fresh("t"))
  assert complete(lost, db, sends, account, turn_id, id)
    == Error(models.AdmissionDenied("claim_lost"))
  assert process.receive(sends, 0) == Error(Nil)
  let assert Ok(Some(usage.Budget(reserved_micro: 0, settled_micro: 0, ..))) =
    usage.budget(db, account:, period: "all")

  let new = meter(fn(_) { Ok(Nil) })
  let assert Ok(_) = complete(new, db, sends, account, turn_id, id)
  assert process.receive(sends, 0) == Ok(id <> "/2")
  assert process.receive(sends, 0) == Error(Nil)
  let assert Ok(Some(usage.Budget(reserved_micro: 0, ..))) =
    usage.budget(db, account:, period: "all")
  Nil
}

pub fn expired_admission_rolls_back_the_mark_and_returns_the_hold_test() -> Nil {
  let db = database()
  let store = usage.postgres(db)
  let account = fresh("a")
  let assert Ok(Nil) =
    usage.set_budget(store, account:, period: "all", limit_micro: 1000)
  let clock = process.new_subject()
  let id = fresh("r") <> "/spare"
  let meter =
    models.guarded_meter(
      db,
      fn(_) { Ok(Nil) },
      fn(_) { Ok([]) },
      fn(_) { Ok(process.send(clock, 91)) },
      fn(_) { Nil },
      fn(_) { Nil },
    )
  let assert Ok(Nil) =
    meter.reserve(ports.Reserve(
      id,
      fresh("t"),
      account,
      "all",
      "other",
      string.repeat("a", 64),
      "v1",
      100,
      1000,
      8,
    ))
  let fits = fn() { process.receive(clock, 0) == Error(Nil) }
  assert meter.mark_sent(id, Some(fits))
    == Error(ports.AdmissionDenied("model_window_expired"))
  assert usage.mark_sent(store, request_id: id) == Error(usage.AlreadyReleased)
  let assert Ok(Some(usage.Budget(reserved_micro: 0, settled_micro: 0, ..))) =
    usage.budget(db, account:, period: "all")
  Nil
}

fn database() -> pog.Connection {
  let assert Ok(url) = envoy.get("DATABASE_URL")
  let assert Ok(config) = storage.pool(process.new_name("limit_pool"), url, 2)
  let assert Ok(started) = pog.start(config)
  started.data
}

fn complete(
  meter: models.Meter,
  db: pog.Connection,
  sends: process.Subject(String),
  account: String,
  turn_id: String,
  request_id: String,
) -> Result(models.Completion, models.Refusal) {
  let provider =
    models.provider(fn(request) {
      process.send(sends, request.request_id)
      Ok(models.Answer(
        model: "model-a",
        output: "synthetic",
        input_tokens: 5,
        output_tokens: 7,
        cached_input_tokens: 0,
        cache_write_tokens: 0,
      ))
    })
  let assert Ok(route) =
    models.route(
      name: "model-a",
      price_version: "v1",
      input_price: 1_000_000,
      output_price: 1_000_000,
      max_output_tokens: 10,
    )
  let assert Ok(policy) =
    models.retry_policy(
      max_attempts: 3,
      first_pause_ms: 1000,
      send_ms: 1000,
      window_ms: 620_000,
    )
  models.complete(
    meter,
    models.postgres(db),
    provider,
    policy,
    ports.Timer(now_ms: fn() { 0 }, sleep: fn(_) { Nil }),
    route,
    spare: None,
    request_id:,
    turn_id:,
    account:,
    period: "all",
    route: "model-a",
    input: "{\"messages\":[{\"role\":\"user\",\"content\":\"a\"}]}",
    image: fn(_) { Error(ports.UnknownImage) },
    turn_limit_micro: 1_000_000_000,
    turn_request_limit: 10,
    show: None,
    go_on: fn() { True },
  )
}

pub fn a_full_cap_of_a_share_refuses_the_reservation_test() -> Nil {
  let assert Ok(url) = envoy.get("DATABASE_URL")
  let assert Ok(config) = storage.pool(process.new_name("limit_pool"), url, 2)
  let assert Ok(started) = pog.start(config)
  let db = started.data
  let store = usage.postgres(db)
  let account = fresh("a")
  let assert Ok(Nil) =
    usage.set_budget(store, account:, period: "all", limit_micro: 1000)

  use #(share, refusal, code) <- list.each([
    #(fresh("person/p"), ports.PersonLimitReached, "person_limit_reached"),
    #(fresh("team/t"), ports.TeamLimitReached, "team_limit_reached"),
    #(fresh("key/k"), ports.KeyLimitReached, "key_limit_reached"),
  ])
  let assert Ok(Nil) =
    usage.set_limit(
      store,
      account: share,
      period: "all",
      limit_micro: Some(100),
    )
  let codes = process.new_subject()
  let meter =
    models.guarded_meter(
      db,
      fn(_) { Ok(Nil) },
      fn(_) { Ok([share]) },
      fn(_) { Ok(Nil) },
      process.send(codes, _),
      fn(_) { Nil },
    )
  let request = fn() {
    let id = fresh("r")
    ports.Reserve(
      request_id: id,
      turn_id: "turn-" <> id,
      account:,
      period: "all",
      route: "chat",
      request_digest: "sha256:" <> id,
      price_version: "v1",
      maximum_micro: 100,
      turn_limit_micro: 1000,
      turn_request_limit: 10,
    )
  }
  assert meter.reserve(request()) == Ok(Nil)
  assert meter.reserve(request()) == Error(refusal)
  // Only the refused reservation is reported, by its fixed code.
  assert process.receive(codes, 0) == Ok(code)
  assert process.receive(codes, 0) == Error(Nil)
}
