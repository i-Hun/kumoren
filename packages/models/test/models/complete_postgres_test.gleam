//// A paid model request on a real PostgreSQL. `DATABASE_URL` must point at a
//// disposable database with every migration applied.

import envoy
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import models
import models/complete/retry
import models/domain
import models/ports
import pog
import qcheck
import storage
import usage

const input = "{\"messages\":[]}"

const other_input = "{\"messages\":[{\"role\":\"user\",\"content\":\"other\"}]}"

const period = "2026-12"

const turn_limit_micro = 1_000_000_000

const turn_request_limit = 2

fn with_db(run: fn(pog.Connection) -> Nil) -> Nil {
  let assert Ok(url) = envoy.get("DATABASE_URL")
  let assert Ok(config) =
    storage.pool(process.new_name("models_test_pool"), url, 4)
  let assert Ok(started) = pog.start(config)
  run(started.data)
  process.send_exit(started.pid)
}

fn fresh(prefix: String) -> String {
  prefix <> "-" <> int.to_string(int.random(1_000_000_000))
}

fn numbers(count: Int) -> List(Int) {
  int.range(from: 1, to: count + 1, with: [], run: list.prepend)
  |> list.reverse
}

fn at_once(jobs: List(fn() -> a)) -> List(a) {
  let inbox: Subject(a) = process.new_subject()
  list.each(jobs, fn(job) { process.spawn(fn() { process.send(inbox, job()) }) })
  list.map(jobs, fn(_) {
    let assert Ok(value) = process.receive(inbox, within: 20_000)
    value
  })
}

fn calls(inbox: Subject(String)) -> List(String) {
  case process.receive(inbox, within: 0) {
    Ok(call) -> [call, ..calls(inbox)]
    Error(Nil) -> []
  }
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

fn scripted(
  inbox: Subject(String),
  reply: Result(models.Answer, models.Interrupted),
) -> models.Provider {
  models.provider(fn(_request) {
    process.send(inbox, "send")
    reply
  })
}

fn budget_of(
  db: pog.Connection,
  account: String,
  period: String,
) -> Option(usage.Budget) {
  let assert Ok(found) = usage.budget(db, account: account, period: period)
  found
}

fn drift_of(db: pog.Connection, account: String) -> List(usage.Drift) {
  let assert Ok(drift) = usage.drift(db)
  list.filter(drift, fn(entry) { entry.account == account })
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

fn quiet_timer() -> models.Timer {
  ports.Timer(now_ms: fn() { 0 }, sleep: fn(_) { Nil })
}

fn complete(
  meter: models.Meter,
  answers: models.Answers,
  provider: models.Provider,
  route: models.Route,
  request_id: String,
  account: String,
  turn_id: String,
) -> Result(models.Completion, models.Refusal) {
  complete_input(
    meter,
    answers,
    provider,
    route,
    request_id,
    account,
    turn_id,
    input,
  )
}

fn complete_input(
  meter: models.Meter,
  answers: models.Answers,
  provider: models.Provider,
  route: models.Route,
  request_id: String,
  account: String,
  turn_id: String,
  input: String,
) -> Result(models.Completion, models.Refusal) {
  models.complete(
    meter,
    answers,
    provider,
    policy(),
    quiet_timer(),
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

fn saved_answer(answer: models.Answer) -> ports.SavedAnswer {
  ports.SavedAnswer(
    input_digest: domain.digest(input),
    model: answer.model,
    output: answer.output,
    input_tokens: answer.input_tokens,
    output_tokens: answer.output_tokens,
    cache: domain.no_cache,
    input_bytes: 15,
    route: "model-a",
  )
}

pub fn quota_exhausted_before_transport_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let limit_micro = maximum(route) - 1
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let provider = scripted(inbox, Ok(answer()))
  assert complete(
      meter,
      answers,
      provider,
      route,
      fresh("r"),
      account,
      fresh("t"),
    )
    == Error(models.BudgetExhausted)
  assert calls(inbox) == []
  assert budget_of(db, account, period)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: 0,
      settled_micro: 0,
    ))
  assert drift_of(db, account) == []
}

pub fn transport_failure_provisional_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let limit_micro = 10 * maximum(route)
  let id = fresh("r")
  let turn = fresh("t")
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let provider =
    scripted(inbox, Error(models.Interrupted(failure: models.Lost("timeout"))))
  assert complete(meter, answers, provider, route, id, account, turn)
    == Error(models.OutcomeUnknown(code: "timeout", retries: []))
  assert budget_of(db, account, period)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: maximum(route),
      settled_micro: 0,
    ))
  assert complete(meter, answers, provider, route, id, account, turn)
    == Error(models.AlreadyRequested)
  assert calls(inbox) == ["send"]
}

pub fn answer_with_usage_is_charged_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let limit_micro = 10 * maximum(route)
  let id = fresh("r")
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let provider = scripted(inbox, Ok(answer()))
  let expected = domain.cost_micro(route, 5, 7, domain.no_cache)
  assert complete(meter, answers, provider, route, id, account, fresh("t"))
    == Ok(
      models.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: models.Charged(cost_micro: expected),
        save_failure: None,
        retries: [],
      ),
    )
  assert answers.find(id) == Ok(Some(saved_answer(answer())))
  assert budget_of(db, account, period)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: 0,
      settled_micro: expected,
    ))
  assert calls(inbox) == ["send"]
  assert drift_of(db, account) == []
}

/// The replay reads the cached tokens from the saved answer and compares them
/// with the stored charge, so one that lost them would be refused.
pub fn a_replay_of_a_cached_call_settles_the_same_charge_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let assert Ok(route) =
    models.caching(
      allowed_route(),
      cached_input_price: 1,
      cache_write_price: 900_000,
      hints: False,
    )
  let account = fresh("a")
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: 10 * maximum(route),
    )
    == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let cached =
    models.Answer(
      model: "model-a",
      output: "hi",
      input_tokens: 500,
      output_tokens: 7,
      cached_input_tokens: 300,
      cache_write_tokens: 100,
    )
  let provider = scripted(inbox, Ok(cached))
  let cost =
    domain.cost_micro(
      route,
      500,
      7,
      domain.Cache(read_tokens: 300, write_tokens: 100),
    )
  let id = fresh("r")
  let turn = fresh("t")
  let first = complete(meter, answers, provider, route, id, account, turn)
  let assert Ok(models.Completion(billing: models.Charged(charged), ..)) = first
  assert charged == cost
  assert complete(meter, answers, provider, route, id, account, turn) == first
  assert calls(inbox) == ["send"]
  assert drift_of(db, account) == []
}

pub fn a_saved_answer_is_replayed_without_another_send_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let limit_micro = 10 * maximum(route)
  let id = fresh("r")
  let turn = fresh("t")
  let expected = domain.cost_micro(route, 5, 7, domain.no_cache)
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let provider = scripted(inbox, Ok(answer()))
  let completed =
    Ok(
      models.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: models.Charged(cost_micro: expected),
        save_failure: None,
        retries: [],
      ),
    )
  assert complete(meter, answers, provider, route, id, account, turn)
    == completed
  assert complete(meter, answers, provider, route, id, account, turn)
    == completed
  assert calls(inbox) == ["send"]
  assert budget_of(db, account, period)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: 0,
      settled_micro: expected,
    ))
  assert drift_of(db, account) == []
}

/// Both request slots are full after two answers. Replaying either saved
/// answer must still work, without another send, reservation or debit.
pub fn replaying_paid_answers_preserves_the_remaining_budget_test() -> Nil {
  use db <- with_db
  let config =
    qcheck.default_config()
    |> qcheck.with_seed(qcheck.seed(143))
    |> qcheck.with_test_count(10)
  let replays =
    qcheck.generic_list(qcheck.bounded_int(1, 2), qcheck.bounded_int(1, 5))
  use replays <- qcheck.run(config, replays)
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let turn = fresh("t")
  let prefix = fresh("r") <> "-"
  let sent = process.new_subject()
  let price = fn(tokens) {
    domain.cost_micro(route, 5, tokens, domain.no_cache)
  }
  // The second reservation fits exactly.
  let limit = maximum(route) + price(1)
  assert usage.set_budget(store, account:, period:, limit_micro: limit)
    == Ok(Nil)
  let _ =
    list.index_fold([1, 2, ..replays], 0, fn(debited, number, i) {
      let text = int.to_string(number)
      let reply = models.Answer(..answer(), output: text, output_tokens: number)
      let provider = scripted(sent, Ok(reply))
      let assert Ok(completed) =
        complete(meter, answers, provider, route, prefix <> text, account, turn)
      assert completed.output == text
      assert completed.billing == models.Charged(price(number))
      let expected = case i < 2 {
        True -> {
          assert calls(sent) == ["send"]
          debited + price(number)
        }
        False -> {
          assert calls(sent) == []
          debited
        }
      }
      let assert Some(budget) = budget_of(db, account, period)
      assert budget.settled_micro == expected
      assert budget.reserved_micro == 0
      assert budget.limit_micro - budget.settled_micro - budget.reserved_micro
        >= 0
      assert usage.turn_costs(db, [turn])
        == Ok([#(turn, usage.TurnCost(expected, 0))])
      expected
    })
  // A fresh turn has request slots, but the account cannot fund another hold.
  let provider = scripted(sent, Ok(answer()))
  assert complete(
      meter,
      answers,
      provider,
      route,
      prefix <> "3",
      account,
      fresh("t"),
    )
    == Error(models.BudgetExhausted)
  assert calls(sent) == []
  assert drift_of(db, account) == []
}

/// A hub that dies after saving the answer but before settling it still charges
/// once at the replay.
pub fn an_answer_saved_before_settlement_is_settled_at_the_replay_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let limit_micro = 10 * maximum(route)
  let id = fresh("r")
  let turn = fresh("t")
  let expected = domain.cost_micro(route, 5, 7, domain.no_cache)
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  assert usage.reserve(
      store,
      request_id: id,
      turn_id: turn,
      account: account,
      period: period,
      route: "model-a",
      request_digest: domain.digest(input),
      price_version: "v1",
      maximum_micro: maximum(route),
      turn_limit_micro: turn_limit_micro,
      turn_request_limit: turn_request_limit,
      shares: [],
    )
    == Ok(usage.Done)
  assert usage.mark_sent(store, request_id: id) == Ok(Nil)
  assert models.postgres(db).save(id, saved_answer(answer())) == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let provider = scripted(inbox, Ok(answer()))
  let completed =
    Ok(
      models.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: models.Charged(cost_micro: expected),
        save_failure: None,
        retries: [],
      ),
    )
  assert complete(meter, answers, provider, route, id, account, turn)
    == completed
  assert complete(meter, answers, provider, route, id, account, turn)
    == completed
  assert calls(inbox) == []
  assert budget_of(db, account, period)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: 0,
      settled_micro: expected,
    ))
  assert drift_of(db, account) == []
}

pub fn another_input_under_the_same_request_id_is_reused_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let limit_micro = 10 * maximum(route)
  let id = fresh("r")
  let turn = fresh("t")
  let expected = domain.cost_micro(route, 5, 7, domain.no_cache)
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let provider = scripted(inbox, Ok(answer()))
  assert complete(meter, answers, provider, route, id, account, turn)
    == Ok(
      models.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: models.Charged(cost_micro: expected),
        save_failure: None,
        retries: [],
      ),
    )
  assert complete_input(
      meter,
      answers,
      provider,
      route,
      id,
      account,
      turn,
      other_input,
    )
    == Error(models.RequestIdReused)
  assert calls(inbox) == ["send"]
  assert budget_of(db, account, period)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: 0,
      settled_micro: expected,
    ))
}

pub fn an_answer_without_usage_is_saved_and_stays_held_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let limit_micro = 10 * maximum(route)
  let id = fresh("r")
  let turn = fresh("t")
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let made =
    models.Answer(
      model: "model-a",
      output: "hi",
      input_tokens: 0,
      output_tokens: 0,
      cached_input_tokens: 0,
      cache_write_tokens: 0,
    )
  let provider = scripted(inbox, Ok(made))
  let held =
    Ok(
      models.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: models.Held(
          maximum_micro: maximum(route),
          reason: models.NoUsage,
        ),
        save_failure: None,
        retries: [],
      ),
    )
  assert complete(meter, answers, provider, route, id, account, turn) == held
  assert complete(meter, answers, provider, route, id, account, turn) == held
  assert calls(inbox) == ["send"]
  assert answers.find(id) == Ok(Some(saved_answer(made)))
  assert budget_of(db, account, period)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: maximum(route),
      settled_micro: 0,
    ))
}

pub fn a_wrong_model_answer_is_saved_and_mismatches_again_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let limit_micro = 10 * maximum(route)
  let id = fresh("r")
  let turn = fresh("t")
  let expected = domain.cost_micro(route, 5, 7, domain.no_cache)
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let wrong =
    models.Answer(
      model: "swapped-model",
      output: "hi",
      input_tokens: 5,
      output_tokens: 7,
      cached_input_tokens: 0,
      cache_write_tokens: 0,
    )
  let provider = scripted(inbox, Ok(wrong))
  let completed =
    Ok(
      models.Completion(
        route: "model-a",
        model: "swapped-model",
        output: "hi",
        billing: models.Charged(cost_micro: expected),
        save_failure: None,
        retries: [],
      ),
    )
  assert complete(meter, answers, provider, route, id, account, turn)
    == completed
  assert complete(meter, answers, provider, route, id, account, turn)
    == completed
  assert calls(inbox) == ["send"]
  assert answers.find(id) == Ok(Some(saved_answer(wrong)))
}

pub fn equal_requests_send_once_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let limit_micro = 10 * maximum(route)
  let id = fresh("r")
  let turn = fresh("t")
  let expected = domain.cost_micro(route, 5, 7, domain.no_cache)
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let provider = scripted(inbox, Ok(answer()))
  let jobs =
    numbers(20)
    |> list.map(fn(_) {
      fn() { complete(meter, answers, provider, route, id, account, turn) }
    })
  let results = at_once(jobs)
  let completed =
    Ok(
      models.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: models.Charged(cost_micro: expected),
        save_failure: None,
        retries: [],
      ),
    )
  let answered = list.count(results, fn(result) { result == completed })
  let refused =
    list.count(results, fn(result) { result == Error(models.AlreadyRequested) })
  assert answered >= 1
  assert answered + refused == 20
  assert calls(inbox) == ["send"]
  assert budget_of(db, account, period)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: 0,
      settled_micro: expected,
    ))
}

pub fn only_five_of_twenty_different_requests_fit_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let limit_micro = 5 * maximum(route)
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: limit_micro,
    )
    == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let provider =
    scripted(inbox, Error(models.Interrupted(failure: models.Lost("timeout"))))
  let jobs =
    numbers(20)
    |> list.map(fn(_) {
      fn() {
        complete(
          meter,
          answers,
          provider,
          route,
          fresh("r"),
          account,
          fresh("t"),
        )
      }
    })
  let results = at_once(jobs)
  assert list.count(results, fn(result) {
      result == Error(models.OutcomeUnknown(code: "timeout", retries: []))
    })
    == 5
  assert list.count(results, fn(result) {
      result == Error(models.BudgetExhausted)
    })
    == 15
  assert list.length(calls(inbox)) == 5
  assert budget_of(db, account, period)
    == Some(usage.Budget(
      limit_micro: limit_micro,
      reserved_micro: limit_micro,
      settled_micro: 0,
    ))
  assert drift_of(db, account) == []
}

/// An interrupted request may have been paid, so it still counts.
pub fn a_turn_without_requests_left_sends_nothing_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let turn = fresh("t")
  assert usage.set_budget(
      store,
      account: account,
      period: period,
      limit_micro: 10 * maximum(route),
    )
    == Ok(Nil)
  let inbox: Subject(String) = process.new_subject()
  let interrupted =
    scripted(inbox, Error(models.Interrupted(failure: models.Lost("timeout"))))
  assert complete(meter, answers, interrupted, route, fresh("r"), account, turn)
    == Error(models.OutcomeUnknown(code: "timeout", retries: []))
  let provider = scripted(inbox, Ok(answer()))
  let assert Ok(_) =
    complete(meter, answers, provider, route, fresh("r"), account, turn)
  assert complete(meter, answers, provider, route, fresh("r"), account, turn)
    == Error(models.TurnRequestsExhausted)
  assert calls(inbox) == ["send", "send"]
}

/// Unlike a send without a settlement, this request has already been paid.
pub fn a_settled_but_unsaved_answer_never_buys_a_second_attempt_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let unavailable =
    ports.Answers(..answers, save: fn(_, _) { Error(ports.AnswersUnavailable) })
  let route = allowed_route()
  let account = fresh("a")
  let turn = fresh("t")
  let id = turn <> "/handoff-5"
  let limit_micro = 10 * maximum(route)
  assert usage.set_budget(store, account:, period:, limit_micro:) == Ok(Nil)
  let sent = process.new_subject()
  let provider =
    models.provider(fn(request) {
      process.send(sent, request.request_id)
      Ok(answer())
    })
  let assert Ok(models.Completion(
    billing: models.Charged(cost),
    save_failure: Some(ports.AnswersUnavailable),
    ..,
  )) = complete(meter, unavailable, provider, route, id, account, turn)
  assert answers.find(id) == Ok(None)
  assert usage.turn_costs(db, [turn]) == Ok([#(turn, usage.TurnCost(cost, 0))])

  // Advance only the age of the original send past the abandonment margin.
  // Reservation, mark_sent and settlement still go through the real meter.
  let aged =
    ports.Meter(..meter, sent_age_ms: fn(key) {
      case meter.sent_age_ms(key) {
        Ok(age) if key == id -> Ok(age + retry.abandoned_after_ms(policy()) + 1)
        other -> other
      }
    })
  let replay = complete(aged, answers, provider, route, id, account, turn)
  assert calls(sent) == [id]
  assert usage.has_reservation(db, id <> "/2") == Ok(False)
  assert usage.turn_costs(db, [turn]) == Ok([#(turn, usage.TurnCost(cost, 0))])
  let assert Error(_) = replay
  Nil
}

/// The hub died between the send and the settlement: the first reservation
/// stays `sent` with its maximum, and the repeat pays under its own.
pub fn a_repeat_of_an_abandoned_send_has_its_own_reservation_test() -> Nil {
  use db <- with_db
  let store = usage.postgres(db)
  let meter = models.meter(store)
  let answers = models.postgres(db)
  let route = allowed_route()
  let account = fresh("a")
  let id = fresh("r")
  let turn = fresh("t")
  let limit_micro = 10 * maximum(route)
  assert usage.set_budget(store, account:, period:, limit_micro:) == Ok(Nil)
  // What a killed hub leaves behind.
  assert meter.reserve(ports.Reserve(
      request_id: id,
      turn_id: turn,
      account:,
      period:,
      route: "model-a",
      request_digest: domain.digest(input),
      price_version: "v1",
      maximum_micro: maximum(route),
      turn_limit_micro:,
      turn_request_limit:,
    ))
    == Ok(Nil)
  assert meter.mark_sent(id, None) == Ok(Nil)
  let assert Ok(policy) =
    models.retry_policy(
      max_attempts: 3,
      first_pause_ms: 1,
      send_ms: 1,
      window_ms: 620_000,
    )
  process.sleep(5100)
  let inbox: Subject(String) = process.new_subject()
  let provider = scripted(inbox, Ok(answer()))
  let expected = domain.cost_micro(route, 5, 7, domain.no_cache)
  assert models.complete(
      meter,
      answers,
      provider,
      policy,
      quiet_timer(),
      route,
      spare: None,
      request_id: id,
      turn_id: turn,
      account:,
      period:,
      route: "model-a",
      input:,
      image: fn(_) { Error(ports.UnknownImage) },
      turn_limit_micro:,
      turn_request_limit:,
      show: None,
      go_on: fn() { True },
    )
    == Ok(
      models.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: models.Charged(cost_micro: expected),
        save_failure: None,
        retries: ["no_answer"],
      ),
    )
  assert calls(inbox) == ["send"]
  assert budget_of(db, account, period)
    == Some(usage.Budget(
      limit_micro:,
      reserved_micro: maximum(route),
      settled_micro: expected,
    ))
  assert usage.mark_sent(store, request_id: id) == Error(usage.AlreadySent)
  assert usage.mark_sent(store, request_id: id <> "/2")
    == Error(usage.AlreadySettled)
}
