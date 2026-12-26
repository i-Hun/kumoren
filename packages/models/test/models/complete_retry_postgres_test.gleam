//// The retry series on a real PostgreSQL. `DATABASE_URL` must point at a
//// disposable database with every migration applied.
////
//// The delay of a pause is taken by a fake clock, so a series of retries runs
//// at once while the reservations, sends and settlements are real.

import envoy
import gleam/erlang/process.{type Pid, type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import models
import models/domain
import models/ports
import pog
import qcheck
import storage
import usage

const input = "{\"messages\":[]}"

const period = "2026-12"

const turn_limit_micro = 1_000_000_000

const turn_request_limit = 10

fn with_db(run: fn(pog.Connection) -> Nil) -> Nil {
  let assert Ok(url) = envoy.get("DATABASE_URL")
  let assert Ok(config) =
    storage.pool(process.new_name("models_retry_test_pool"), url, 4)
  let assert Ok(started) = pog.start(config)
  run(started.data)
}

fn fresh(prefix: String) -> String {
  prefix <> "-" <> int.to_string(int.random(1_000_000_000))
}

fn allowed_route() -> models.Route {
  let assert Ok(route) =
    models.route(
      name: "model-a",
      price_version: "v1",
      input_price: 500_000,
      output_price: 2_000_000,
      max_output_tokens: 100,
    )
  route
}

fn maximum(route: models.Route) -> Int {
  domain.maximum_micro(route, input, images: 0)
}

fn answer() -> models.Answer {
  models.Answer(
    model: "model-a",
    output: "hi",
    input_tokens: 5,
    output_tokens: 7,
    cached_input_tokens: 0,
    cache_write_tokens: 0,
  )
}

fn policy() -> models.Policy {
  let assert Ok(policy) =
    models.retry_policy(
      max_attempts: 3,
      first_pause_ms: 1000,
      send_ms: 1000,
      window_ms: 620_000,
    )
  policy
}

/// A timer of zero time: a pause is instant and the window never closes.
fn zero_timer() -> ports.Timer {
  ports.Timer(now_ms: fn() { 0 }, sleep: fn(_) { Nil })
}

/// Replays a prepared list of replies and writes every request id it saw.
fn scripted(
  replies: Subject(Result(models.Answer, models.Interrupted)),
  seen: Subject(String),
) -> models.Provider {
  models.provider(fn(request) {
    process.send(seen, request.request_id)
    let assert Ok(reply) = process.receive(replies, within: 0)
    reply
  })
}

fn seen_ids(seen: Subject(String)) -> List(String) {
  case process.receive(seen, within: 0) {
    Ok(id) -> [id, ..seen_ids(seen)]
    Error(Nil) -> []
  }
}

fn code(failure: models.Failure) -> String {
  case failure {
    models.NotConnected -> "connect"
    models.Refused(status:, ..) -> "http_" <> int.to_string(status)
    models.Lost(code:) -> code
    models.Unusable(code:) -> code
  }
}

fn refused(status: Int, wait: models.Wait) -> models.Interrupted {
  models.Interrupted(failure: models.Refused(status:, wait:))
}

fn complete(
  meter: models.Meter,
  answers: models.Answers,
  provider: models.Provider,
  route: models.Route,
  request_id: String,
  account: String,
) -> Result(models.Completion, models.Refusal) {
  complete_on(meter, answers, provider, route, request_id, account, fresh("t"))
}

fn complete_on(
  meter: models.Meter,
  answers: models.Answers,
  provider: models.Provider,
  route: models.Route,
  request_id: String,
  account: String,
  turn_id: String,
) -> Result(models.Completion, models.Refusal) {
  models.complete(
    meter,
    answers,
    provider,
    policy(),
    zero_timer(),
    route,
    spare: None,
    request_id: request_id,
    turn_id: turn_id,
    account: account,
    period: period,
    route: "model-a",
    input: input,
    image: fn(_) { Error(ports.UnknownImage) },
    turn_limit_micro: turn_limit_micro,
    turn_request_limit: turn_request_limit,
    show: None,
    go_on: fn() { True },
  )
}

fn budget_of(db: pog.Connection, account: String) -> Option(usage.Budget) {
  let assert Ok(found) = usage.budget(db, account: account, period: period)
  found
}

fn drift_of(db: pog.Connection, account: String) -> List(usage.Drift) {
  let assert Ok(drift) = usage.drift(db)
  list.filter(drift, fn(entry) { entry.account == account })
}

/// A refusal of a temporary kind, which the policy may repeat.
fn temporary() -> qcheck.Generator(models.Failure) {
  let status =
    qcheck.from_generators(qcheck.constant(429), [
      qcheck.constant(500),
      qcheck.constant(503),
      qcheck.constant(529),
    ])
  let wait =
    qcheck.from_generators(qcheck.constant(models.NotAsked), [
      qcheck.map(qcheck.bounded_int(0, 5000), fn(ms) { models.AskedMs(ms) }),
    ])
  qcheck.from_generators(
    qcheck.map2(status, wait, fn(status, wait) {
      models.Refused(status:, wait:)
    }),
    [qcheck.constant(models.NotConnected)],
  )
}

type Last {
  Answered
  Failed(models.Failure)
}

fn last() -> qcheck.Generator(Last) {
  qcheck.from_generators(qcheck.constant(Answered), [
    qcheck.constant(Failed(models.Lost("timeout"))),
    qcheck.constant(Failed(models.Refused(status: 401, wait: models.NotAsked))),
    qcheck.constant(Failed(models.Unusable("tls"))),
  ])
}

type Scenario {
  Scenario(temporary: List(models.Failure), last: Last)
}

/// What the series of sends must leave counted, worked out from the names of
/// the steps alone: every interrupted attempt keeps its maximum, a complete
/// answer replaces the maximum of its own attempt with the real price.
fn held_micro(scenario: Scenario, maximum_micro: Int) -> Int {
  let temporary = list.length(scenario.temporary)
  let held = { temporary + 1 } * maximum_micro
  let earlier = temporary * maximum_micro
  case temporary >= 3, scenario.last {
    True, Answered | True, Failed(_) -> 3 * maximum_micro
    False, Answered -> earlier
    False, Failed(_) -> held
  }
}

fn settled_micro(scenario: Scenario, cost_micro: Int) -> Int {
  case list.length(scenario.temporary) >= 3, scenario.last {
    False, Answered -> cost_micro
    True, Answered | True, Failed(_) | False, Failed(_) -> 0
  }
}

fn check_scenario(db: pog.Connection, scenario: Scenario) -> Nil {
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let maximum_micro = maximum(route)
  let cost_micro = domain.cost_micro(route, 5, 7, domain.no_cache)
  let account = fresh("a")
  let request_id = fresh("r")
  let limit_micro = 10 * maximum_micro
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let replies: Subject(Result(models.Answer, models.Interrupted)) =
    process.new_subject()
  let seen: Subject(String) = process.new_subject()
  list.each(scenario.temporary, fn(failure) {
    process.send(replies, Error(models.Interrupted(failure: failure)))
  })
  case scenario.last {
    Answered -> process.send(replies, Ok(answer()))
    Failed(failure) ->
      process.send(replies, Error(models.Interrupted(failure: failure)))
  }
  let result =
    complete(
      meter,
      answers,
      scripted(replies, seen),
      route,
      request_id,
      account,
    )
  let expected_result = expected_result_of(scenario, cost_micro)
  assert result == expected_result
  let expected_ids = case list.length(scenario.temporary) >= 3 {
    True ->
      list.map([1, 2, 3], fn(number) {
        case number {
          1 -> request_id
          _ -> request_id <> "/" <> int.to_string(number)
        }
      })
    False -> {
      let count = list.length(scenario.temporary) + 1
      list.map(
        int.range(from: 1, to: count + 1, with: [], run: list.prepend)
          |> list.reverse,
        fn(number) {
          case number {
            1 -> request_id
            _ -> request_id <> "/" <> int.to_string(number)
          }
        },
      )
    }
  }
  assert seen_ids(seen) == expected_ids
  let held = held_micro(scenario, maximum_micro)
  let settled = settled_micro(scenario, cost_micro)
  assert budget_of(db, account)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: held,
      settled_micro: settled,
    ))
  assert drift_of(db, account) == []
}

/// Every series of temporary refusals followed by a complete answer or a final
/// refusal: whatever the step it ends at, the reserves and the settlements
/// agree with the budget.
pub fn reserves_and_settlements_agree_at_any_step_test() -> Nil {
  use db <- with_db
  let config =
    qcheck.default_config()
    |> qcheck.with_test_count(24)
    |> qcheck.with_seed(qcheck.seed(2026))
  let scenario =
    qcheck.map2(
      qcheck.generic_list(temporary(), qcheck.bounded_int(0, 4)),
      last(),
      Scenario,
    )
  use s <- qcheck.run(config, scenario)
  check_scenario(db, s)
}

/// Three temporary refusals end the series at the limit of attempts, and the
/// answer that would have been next is never sent.
pub fn the_third_refusal_ends_the_series_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let maximum_micro = maximum(route)
  let account = fresh("a")
  let request_id = fresh("r")
  let limit_micro = 10 * maximum_micro
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let replies: Subject(Result(models.Answer, models.Interrupted)) =
    process.new_subject()
  let seen: Subject(String) = process.new_subject()
  list.each([429, 500, 503], fn(status) {
    process.send(replies, Error(refused(status, models.NotAsked)))
  })
  process.send(replies, Ok(answer()))
  assert complete(
      meter,
      answers,
      scripted(replies, seen),
      route,
      request_id,
      account,
    )
    == Error(
      models.OutcomeUnknown(code: "http_503", retries: ["http_429", "http_500"]),
    )
  assert seen_ids(seen) == [request_id, request_id <> "/2", request_id <> "/3"]
  assert budget_of(db, account)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: 3 * maximum_micro,
      settled_micro: 0,
    ))
  assert drift_of(db, account) == []
}

/// A lost settlement reply is not lost money: the real price is counted and
/// the hold of that attempt is gone.
pub fn a_lost_settlement_reply_is_counted_at_the_real_price_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let route = allowed_route()
  let cost_micro = domain.cost_micro(route, 5, 7, domain.no_cache)
  let account = fresh("a")
  let limit_micro = 10 * maximum(route)
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let inner = models.meter(store)
  let answers = models.postgres(db)
  let meter =
    ports.Meter(
      reserve: inner.reserve,
      mark_sent: inner.mark_sent,
      settle: fn(request_id, usage_report) {
        case inner.settle(request_id, usage_report) {
          Ok(_) -> Error(ports.MeterUnavailable)
          Error(error) -> Error(error)
        }
      },
      sent_age_ms: inner.sent_age_ms,
    )
  let provider = models.provider(fn(_request) { Ok(answer()) })
  let assert Ok(completion) =
    complete(meter, answers, provider, route, fresh("r"), account)
  assert completion.billing
    == models.Held(
      maximum_micro: maximum(route),
      reason: models.NotRecorded(detail: "meter unavailable"),
    )
  assert budget_of(db, account)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: 0,
      settled_micro: cost_micro,
    ))
  assert drift_of(db, account) == []
}

fn fill_replies(
  scenario: Scenario,
) -> Subject(Result(models.Answer, models.Interrupted)) {
  let replies: Subject(Result(models.Answer, models.Interrupted)) =
    process.new_subject()
  list.each(scenario.temporary, fn(failure) {
    process.send(replies, Error(models.Interrupted(failure: failure)))
  })
  case scenario.last {
    Answered -> process.send(replies, Ok(answer()))
    Failed(failure) ->
      process.send(replies, Error(models.Interrupted(failure: failure)))
  }
  replies
}

fn expected_result_of(
  scenario: Scenario,
  cost_micro: Int,
) -> Result(models.Completion, models.Refusal) {
  let temporary_codes = list.map(scenario.temporary, code)
  case list.length(scenario.temporary) >= 3, scenario.last {
    True, Answered | True, Failed(_) -> {
      let codes = list.take(temporary_codes, 2)
      let third = list.drop(temporary_codes, 2) |> list.first
      let assert Ok(last_code) = third
      Error(models.OutcomeUnknown(code: last_code, retries: codes))
    }
    False, Answered ->
      Ok(models.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: models.Charged(cost_micro: cost_micro),
        save_failure: None,
        retries: temporary_codes,
      ))
    False, Failed(failure) ->
      Error(models.OutcomeUnknown(code: code(failure), retries: temporary_codes))
  }
}

fn attempt_count(scenario: Scenario) -> Int {
  let temporary = list.length(scenario.temporary)
  case temporary >= 3 {
    True -> 3
    False -> temporary + 1
  }
}

/// Every port call of the handler is counted as two gates: before the call and
/// after it.
fn steps_count(scenario: Scenario) -> Int {
  let base = attempt_count(scenario) * 6
  case list.length(scenario.temporary) < 3, scenario.last {
    True, Answered -> base + 2
    True, Failed(_) | False, Answered | False, Failed(_) -> base
  }
}

fn cut_and_repeat(
  db: pog.Connection,
  route: models.Route,
  scenario: Scenario,
  point: Int,
) -> Cut {
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let account = fresh("a")
  let request_id = fresh("r")
  let turn = fresh("t")
  let limit_micro = 10 * maximum(route)
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let seen: Subject(String) = process.new_subject()
  let steps: Subject(Nil) = process.new_subject()
  let hello: Subject(Subject(Nil)) = process.new_subject()
  let done: Subject(Result(models.Completion, models.Refusal)) =
    process.new_subject()
  let worker =
    process.spawn_unlinked(fn() {
      // A subject may be received from only by its owner, so the worker makes
      // its own gate replies and tells the test where to send them.
      let ack: Subject(Nil) = process.new_subject()
      process.send(hello, ack)
      let first_meter = observed_meter(meter, steps, ack)
      let first_provider =
        observed_provider(scripted(fill_replies(scenario), seen), steps, ack)
      let result =
        complete_on(
          first_meter,
          answers,
          first_provider,
          route,
          request_id,
          account,
          turn,
        )
      process.send(done, result)
    })
  let assert Ok(ack) = process.receive(hello, within: 5000)
  control(worker, steps, ack, point, 0)
  wait_dead(worker, 200)
  process.sleep(30)
  let result =
    complete_on(
      meter,
      answers,
      scripted(fill_replies(scenario), seen),
      route,
      request_id,
      account,
      turn,
    )
  Cut(
    result: result,
    sends: seen_ids(seen),
    budget: budget_of(db, account),
    drift: drift_of(db, account),
  )
}

/// The worker sends one step before and one after every call of the meter or
/// the provider, and waits for the `ack` of the test after each. When the
/// count reaches `point` the test kills the worker instead of letting it go —
/// so the cut falls exactly between two operations.
fn control(
  worker: Pid,
  steps: Subject(Nil),
  ack: Subject(Nil),
  point: Int,
  at: Int,
) -> Nil {
  let assert Ok(Nil) = process.receive(steps, within: 20_000)
  case at == point {
    True -> process.kill(worker)
    False -> {
      process.send(ack, Nil)
      control(worker, steps, ack, point, at + 1)
    }
  }
}

fn wait_dead(worker: Pid, tries: Int) -> Nil {
  case process.is_alive(worker) && tries > 0 {
    True -> {
      process.sleep(10)
      wait_dead(worker, tries - 1)
    }
    False -> Nil
  }
}

fn gate(steps: Subject(Nil), ack: Subject(Nil)) -> Nil {
  process.send(steps, Nil)
  let _ = process.receive(ack, within: 20_000)
  Nil
}

fn observed_meter(
  inner: ports.Meter,
  steps: Subject(Nil),
  ack: Subject(Nil),
) -> ports.Meter {
  ports.Meter(
    reserve: fn(reserve) {
      gate(steps, ack)
      let result = inner.reserve(reserve)
      gate(steps, ack)
      result
    },
    mark_sent: fn(request_id, in_time) {
      gate(steps, ack)
      let result = inner.mark_sent(request_id, in_time)
      gate(steps, ack)
      result
    },
    settle: fn(request_id, usage_report) {
      gate(steps, ack)
      let result = inner.settle(request_id, usage_report)
      gate(steps, ack)
      result
    },
    sent_age_ms: inner.sent_age_ms,
  )
}

fn observed_provider(
  inner: ports.Provider,
  steps: Subject(Nil),
  ack: Subject(Nil),
) -> ports.Provider {
  ports.Provider(send: fn(request) {
    gate(steps, ack)
    let result = inner.send(request)
    gate(steps, ack)
    result
  })
}

fn distinct(ids: List(String)) -> Bool {
  case ids {
    [] -> True
    [first, ..rest] -> !list.contains(rest, first) && distinct(rest)
  }
}

fn check_cut(
  cut: Cut,
  scenario: Scenario,
  point: Int,
  route: models.Route,
) -> Nil {
  let maximum_micro = maximum(route)
  let cost_micro = domain.cost_micro(route, 5, 7, domain.no_cache)
  let limit_micro = 10 * maximum_micro
  assert cut.drift == []
  let total = list.length(cut.sends)
  assert total <= 3
  assert distinct(cut.sends)
  // Before `mark_sent` of the first attempt is stored, nothing was sent and
  // the repeat finishes the series; after it, the repeat is refused.
  let expected = case point <= 2 {
    True -> expected_result_of(scenario, cost_micro)
    False ->
      case scenario.temporary, scenario.last {
        [], Answered if point >= 6 ->
          Ok(
            models.Completion(
              route: "model-a",
              model: "model-a",
              output: "hi",
              billing: models.Charged(cost_micro: cost_micro),
              save_failure: None,
              retries: [],
            ),
          )
        _, Answered | _, Failed(_) -> Error(models.AlreadyRequested)
      }
  }
  assert cut.result == expected
  let assert Some(budget) = cut.budget
  assert budget.limit_micro == limit_micro
  let settled = budget.settled_micro
  let settled_count = settled / cost_micro
  assert settled == settled_count * cost_micro
  assert settled_count <= total
  let counted = settled + { total - settled_count } * maximum_micro
  assert budget.reserved_micro + budget.settled_micro >= counted
}

type Cut {
  Cut(
    result: Result(models.Completion, models.Refusal),
    sends: List(String),
    budget: Option(usage.Budget),
    drift: List(usage.Drift),
  )
}

/// The worker is killed between two operations at every step of a series
/// 429 -> complete answer, and then the same call with the same request id is
/// repeated. Whatever the step, the books of the account agree.
pub fn every_cut_point_of_a_429_then_answer_holds_test() -> Nil {
  use db <- with_db
  let route = allowed_route()
  let scenario =
    Scenario([models.Refused(status: 429, wait: models.NotAsked)], Answered)
  let count = steps_count(scenario)
  assert count == 14
  let points = int.range(from: 0, to: count, with: [], run: list.prepend)
  use point <- list.each(points)
  let cut = cut_and_repeat(db, route, scenario, point)
  check_cut(cut, scenario, point, route)
}

/// A random series of replies and a random cut point: the repeat of the same
/// call never breaks the account.
pub fn a_killed_call_and_its_repeat_keep_the_books_test() -> Nil {
  use db <- with_db
  let config =
    qcheck.default_config()
    |> qcheck.with_test_count(12)
    |> qcheck.with_seed(qcheck.seed(77))
  let cuts =
    qcheck.bind(scenario(), fn(scenario) {
      qcheck.map(qcheck.bounded_int(0, steps_count(scenario) - 1), fn(point) {
        #(scenario, point)
      })
    })
  use #(scenario, point) <- qcheck.run(config, cuts)
  let route = allowed_route()
  let cut = cut_and_repeat(db, route, scenario, point)
  check_cut(cut, scenario, point, route)
}

fn scenario() -> qcheck.Generator(Scenario) {
  qcheck.map2(
    qcheck.generic_list(temporary(), qcheck.bounded_int(0, 4)),
    last(),
    Scenario,
  )
}
