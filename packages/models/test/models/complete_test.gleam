//// Behaviour of the complete slice with a fake meter, answers store and
//// scripted provider. All three write every call into one subject, so the test
//// sees their order.

import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import models/complete/billing
import models/complete/handler
import models/complete/retry
import models/complete/series
import models/domain
import models/input as model_input
import models/ports

const input = "{\"messages\":[]}"

fn allowed_route() -> domain.Route {
  let assert Ok(route) =
    domain.route(
      name: "model-a",
      price_version: "v1",
      input_price: 500_000,
      output_price: 2_000_000,
      max_output_tokens: 100,
    )
  route
}

fn answer() -> domain.Answer {
  domain.Answer(
    model: "model-a",
    output: "hi",
    input_tokens: 5,
    output_tokens: 7,
    cache: domain.no_cache,
  )
}

fn command(route: String) -> series.Command {
  series.Command(
    spare: None,
    request_id: "r-1",
    turn_id: "t-1",
    account: "a-1",
    period: "2026-12",
    route: route,
    input: input,
    image: fn(_) { Error(ports.UnknownImage) },
    turn_limit_micro: 1_000_000,
    turn_request_limit: 12,
    show: None,
  )
}

fn fake_meter(
  inbox: Subject(String),
  reserve_result: Result(Nil, ports.MeterError),
  mark_sent_result: Result(Nil, ports.MeterError),
  settle_result: Result(Nil, ports.MeterError),
) -> ports.Meter {
  ports.Meter(
    reserve: fn(_request) {
      process.send(inbox, "reserve")
      reserve_result
    },
    mark_sent: fn(_request_id, _) {
      process.send(inbox, "mark_sent")
      mark_sent_result
    },
    settle: fn(_request_id, _usage) {
      process.send(inbox, "settle")
      settle_result
    },
    sent_age_ms: fn(_) { Ok(0) },
  )
}

fn fake_answers(
  inbox: Subject(String),
  find_result: Result(Option(ports.SavedAnswer), ports.AnswerError),
  save_result: Result(Nil, ports.AnswerError),
) -> ports.Answers {
  ports.Answers(
    find: fn(_request_id) {
      process.send(inbox, "find")
      find_result
    },
    save: fn(_request_id, _saved) {
      process.send(inbox, "save")
      save_result
    },
  )
}

fn empty_answers(inbox: Subject(String)) -> ports.Answers {
  fake_answers(inbox, Ok(None), Ok(Nil))
}

fn fake_provider(
  inbox: Subject(String),
  result: Result(domain.Answer, ports.Interrupted),
) -> ports.Provider {
  ports.Provider(send: fn(_request) {
    process.send(inbox, "send")
    result
  })
}

fn calls(inbox: Subject(String)) -> List(String) {
  case process.receive(inbox, within: 0) {
    Ok(call) -> [call, ..calls(inbox)]
    Error(Nil) -> []
  }
}

pub fn gateway_refuses_other_model_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let provider = fake_provider(inbox, Ok(answer()))
  assert handle(
      meter,
      empty_answers(inbox),
      provider,
      allowed_route(),
      command("model-b"),
    )
    == Error(handler.RouteNotAllowed)
  assert calls(inbox) == []
}

pub fn calls_happen_in_one_order_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let provider = fake_provider(inbox, Ok(answer()))
  let route = allowed_route()
  assert handle(
      meter,
      empty_answers(inbox),
      provider,
      route,
      command("model-a"),
    )
    == Ok(
      handler.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: billing.Charged(cost_micro: domain.cost_micro(
          route,
          5,
          7,
          domain.no_cache,
        )),
        save_failure: None,
        retries: [],
      ),
    )
  assert calls(inbox)
    == ["find", "reserve", "mark_sent", "send", "save", "settle"]
}

pub fn each_call_gets_the_exact_values_test() -> Nil {
  let route = allowed_route()
  let maximum = domain.maximum_micro(route, input, images: 0)
  let digest = domain.digest(input)
  let answer_costs = domain.cost_micro(route, 5, 7, domain.no_cache)
  let meter =
    ports.Meter(
      reserve: fn(request) {
        assert request.request_id == "r-1"
        assert request.turn_id == "t-1"
        assert request.account == "a-1"
        assert request.period == "2026-12"
        assert request.route == "model-a"
        assert request.maximum_micro == maximum
        assert request.request_digest == digest
        assert request.price_version == "v1"
        assert request.turn_limit_micro == 1_000_000
        assert request.turn_request_limit == 12
        Ok(Nil)
      },
      mark_sent: fn(request_id, _) {
        assert request_id == "r-1"
        Ok(Nil)
      },
      settle: fn(request_id, settled) {
        assert request_id == "r-1"
        assert settled.model_actual == "model-a-2026"
        assert settled.input_tokens == 5
        assert settled.output_tokens == 7
        assert settled.cost_micro == answer_costs
        Ok(Nil)
      },
      sent_age_ms: fn(_) { Ok(0) },
    )
  let answers =
    ports.Answers(
      find: fn(request_id) {
        assert request_id == "r-1"
        Ok(None)
      },
      save: fn(request_id, saved) {
        assert request_id == "r-1"
        assert saved.input_digest == digest
        assert saved.model == "model-a-2026"
        assert saved.output == "hi"
        assert saved.input_tokens == 5
        assert saved.output_tokens == 7
        Ok(Nil)
      },
    )
  let provider =
    ports.Provider(send: fn(request) {
      assert request.request_id == "r-1"
      assert request.route == "model-a"
      assert model_input.text(request.input) == input
      assert request.max_output_tokens == domain.max_output_tokens(route)
      Ok(domain.Answer(
        model: "model-a-2026",
        output: "hi",
        input_tokens: 5,
        output_tokens: 7,
        cache: domain.no_cache,
      ))
    })
  assert handle(meter, answers, provider, route, command("model-a"))
    == Ok(
      handler.Completion(
        route: "model-a",
        model: "model-a-2026",
        output: "hi",
        billing: billing.Charged(cost_micro: answer_costs),
        save_failure: None,
        retries: [],
      ),
    )
}

pub fn a_saved_answer_is_replayed_without_reserve_or_send_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let route = allowed_route()
  let answer_costs = domain.cost_micro(route, 5, 7, domain.no_cache)
  let meter =
    ports.Meter(
      reserve: fn(_) {
        process.send(inbox, "reserve")
        Ok(Nil)
      },
      mark_sent: fn(_, _) {
        process.send(inbox, "mark_sent")
        Ok(Nil)
      },
      settle: fn(request_id, settled) {
        process.send(inbox, "settle")
        assert request_id == "r-1"
        assert settled.model_actual == "model-a-2026"
        assert settled.input_tokens == 5
        assert settled.output_tokens == 7
        assert settled.cost_micro == answer_costs
        Ok(Nil)
      },
      sent_age_ms: fn(_) { Ok(0) },
    )
  let answers =
    fake_answers(
      inbox,
      Ok(
        Some(ports.SavedAnswer(
          input_digest: domain.digest(input),
          model: "model-a-2026",
          output: "saved",
          input_tokens: 5,
          output_tokens: 7,
          cache: domain.no_cache,
          input_bytes: 0,
          route: "model-a",
        )),
      ),
      Ok(Nil),
    )
  let provider = fake_provider(inbox, Ok(answer()))
  assert handle(meter, answers, provider, route, command("model-a"))
    == Ok(
      handler.Completion(
        route: "model-a",
        model: "model-a-2026",
        output: "saved",
        billing: billing.Charged(cost_micro: answer_costs),
        save_failure: None,
        retries: [],
      ),
    )
  assert calls(inbox) == ["find", "settle"]
}

pub fn a_saved_answer_with_another_digest_is_a_reused_key_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let answers =
    fake_answers(
      inbox,
      Ok(
        Some(ports.SavedAnswer(
          input_digest: domain.digest(
            "{\"messages\":[{\"role\":\"user\",\"content\":\"x\"}]}",
          ),
          model: "model-a",
          output: "saved",
          input_tokens: 5,
          output_tokens: 7,
          cache: domain.no_cache,
          input_bytes: 0,
          route: "model-a",
        )),
      ),
      Ok(Nil),
    )
  let provider = fake_provider(inbox, Ok(answer()))
  assert handle(meter, answers, provider, allowed_route(), command("model-a"))
    == Error(handler.RequestIdReused)
  assert calls(inbox) == ["find"]
}

pub fn a_failed_find_is_retryable_and_sends_nothing_test() -> Nil {
  use #(failure, detail) <- list.each([
    #(ports.AnswersUnavailable, "store unreachable"),
    #(ports.AnswersFailed(detail: "bad stored answer"), "bad stored answer"),
  ])
  let inbox: Subject(String) = process.new_subject()
  let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let answers = fake_answers(inbox, Error(failure), Ok(Nil))
  let provider = fake_provider(inbox, Ok(answer()))
  assert handle(meter, answers, provider, allowed_route(), command("model-a"))
    == Error(handler.AnswersUnavailable(detail:))
  assert calls(inbox) == ["find"]
}

pub fn a_failed_save_still_returns_and_settles_the_answer_test() -> Nil {
  use failure <- list.each([
    ports.AnswersFailed(detail: "db down"),
    ports.AnswersUnavailable,
  ])
  let inbox: Subject(String) = process.new_subject()
  let route = allowed_route()
  let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let answers = fake_answers(inbox, Ok(None), Error(failure))
  let provider = fake_provider(inbox, Ok(answer()))
  assert handle(meter, answers, provider, route, command("model-a"))
    == Ok(
      handler.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: billing.Charged(cost_micro: domain.cost_micro(
          route,
          5,
          7,
          domain.no_cache,
        )),
        save_failure: Some(failure),
        retries: [],
      ),
    )
  assert calls(inbox)
    == ["find", "reserve", "mark_sent", "send", "save", "settle"]
}

pub fn an_unusable_saved_answer_stays_held_on_replay_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let route = allowed_route()
  let maximum = domain.maximum_micro(route, input, images: 0)
  let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let answers =
    fake_answers(
      inbox,
      Ok(
        Some(ports.SavedAnswer(
          input_digest: domain.digest(input),
          model: "model-a",
          output: "hi",
          input_tokens: 0,
          output_tokens: 7,
          cache: domain.no_cache,
          input_bytes: 0,
          route: "model-a",
        )),
      ),
      Ok(Nil),
    )
  let provider = fake_provider(inbox, Ok(answer()))
  assert handle(meter, answers, provider, route, command("model-a"))
    == Ok(
      handler.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: billing.Held(maximum_micro: maximum, reason: billing.NoUsage),
        save_failure: None,
        retries: [],
      ),
    )
  assert calls(inbox) == ["find"]
}

pub fn reserve_refusals_never_send_test() -> Nil {
  let refusals = [
    #(ports.BudgetExhausted, handler.BudgetExhausted),
    #(ports.PersonLimitReached, handler.PersonLimitReached),
    #(ports.TeamLimitReached, handler.TeamLimitReached),
    #(ports.KeyLimitReached, handler.KeyLimitReached),
    #(ports.TurnLimitReached, handler.TurnLimitReached),
    #(ports.TurnRequestsExhausted, handler.TurnRequestsExhausted),
    #(ports.RequestIdReused, handler.RequestIdReused),
    #(ports.AlreadyRequested, handler.AlreadyRequested),
    #(ports.AlreadyReleased, handler.AlreadyReleased),
    #(ports.MeterUnavailable, handler.MeterUnavailable),
    #(ports.MeterRefused(detail: "no"), handler.MeterRefused(detail: "no")),
  ]
  list.each(refusals, fn(pair) {
    let inbox: Subject(String) = process.new_subject()
    let meter = fake_meter(inbox, Error(pair.0), Ok(Nil), Ok(Nil))
    let provider = fake_provider(inbox, Ok(answer()))
    assert handle(
        meter,
        empty_answers(inbox),
        provider,
        allowed_route(),
        command("model-a"),
      )
      == Error(pair.1)
    assert calls(inbox) == ["find", "reserve"]
  })
}

pub fn mark_sent_refusals_never_send_test() -> Nil {
  let refusals = [
    #(ports.BudgetExhausted, handler.BudgetExhausted),
    #(ports.PersonLimitReached, handler.PersonLimitReached),
    #(ports.TeamLimitReached, handler.TeamLimitReached),
    #(ports.KeyLimitReached, handler.KeyLimitReached),
    #(ports.TurnLimitReached, handler.TurnLimitReached),
    #(ports.TurnRequestsExhausted, handler.TurnRequestsExhausted),
    #(ports.RequestIdReused, handler.RequestIdReused),
    #(ports.AlreadyRequested, handler.AlreadyRequested),
    #(ports.MeterUnavailable, handler.MeterUnavailable),
    #(ports.MeterRefused(detail: "no"), handler.MeterRefused(detail: "no")),
  ]
  list.each(refusals, fn(pair) {
    let inbox: Subject(String) = process.new_subject()
    let meter = fake_meter(inbox, Ok(Nil), Error(pair.0), Ok(Nil))
    let provider = fake_provider(inbox, Ok(answer()))
    assert handle(
        meter,
        empty_answers(inbox),
        provider,
        allowed_route(),
        command("model-a"),
      )
      == Error(pair.1)
    assert calls(inbox) == ["find", "reserve", "mark_sent"]
  })
}

pub fn interrupted_answer_is_outcome_unknown_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let provider =
    fake_provider(inbox, Error(ports.Interrupted(domain.Lost("timeout"))))
  assert handle(
      meter,
      empty_answers(inbox),
      provider,
      allowed_route(),
      command("model-a"),
    )
    == Error(handler.OutcomeUnknown(code: "timeout", retries: []))
  assert calls(inbox) == ["find", "reserve", "mark_sent", "send"]
}

pub fn answer_without_usage_is_saved_and_held_test() -> Nil {
  let route = allowed_route()
  let maximum = domain.maximum_micro(route, input, images: 0)
  list.each([#(0, 5), #(5, -1), #(5, 0)], fn(pair) {
    let inbox: Subject(String) = process.new_subject()
    let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
    let provider =
      fake_provider(
        inbox,
        Ok(domain.Answer(
          model: "model-a",
          output: "hi",
          input_tokens: pair.0,
          output_tokens: pair.1,
          cache: domain.no_cache,
        )),
      )
    assert handle(
        meter,
        empty_answers(inbox),
        provider,
        route,
        command("model-a"),
      )
      == Ok(
        handler.Completion(
          route: "model-a",
          model: "model-a",
          output: "hi",
          billing: billing.Held(maximum_micro: maximum, reason: billing.NoUsage),
          save_failure: None,
          retries: [],
        ),
      )
    assert calls(inbox) == ["find", "reserve", "mark_sent", "send", "save"]
  })
}

pub fn failed_settlement_keeps_the_hold_test() -> Nil {
  let route = allowed_route()
  let maximum = domain.maximum_micro(route, input, images: 0)
  let failures = [
    #(ports.MeterRefused(detail: "db down"), "db down"),
    #(ports.MeterUnavailable, "meter unavailable"),
    #(ports.BudgetExhausted, "budget exhausted"),
    #(ports.PersonLimitReached, "person limit reached"),
    #(ports.TeamLimitReached, "team limit reached"),
    #(ports.KeyLimitReached, "key limit reached"),
    #(ports.TurnLimitReached, "turn limit reached"),
    #(ports.TurnRequestsExhausted, "turn requests exhausted"),
    #(ports.RequestIdReused, "request id reused"),
    #(ports.AlreadyRequested, "already requested"),
    #(ports.AlreadyReleased, "already released"),
  ]
  list.each(failures, fn(pair) {
    let inbox: Subject(String) = process.new_subject()
    let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Error(pair.0))
    let provider = fake_provider(inbox, Ok(answer()))
    assert handle(
        meter,
        empty_answers(inbox),
        provider,
        route,
        command("model-a"),
      )
      == Ok(
        handler.Completion(
          route: "model-a",
          model: "model-a",
          output: "hi",
          billing: billing.Held(
            maximum_micro: maximum,
            reason: billing.NotRecorded(detail: pair.1),
          ),
          save_failure: None,
          retries: [],
        ),
      )
    // Only a settlement that may succeed later is tried again.
    let settles = case pair.0 == ports.MeterUnavailable {
      True -> 7
      False -> 1
    }
    assert calls(inbox)
      == list.append(
        ["find", "reserve", "mark_sent", "send", "save"],
        list.repeat("settle", settles),
      )
  })
}

/// Gives these values one after another, and the last one from then on.
fn one_by_one(values: List(value), last: value) -> fn() -> value {
  let queue = process.new_subject()
  list.each(values, process.send(queue, _))
  fn() { process.receive(queue, within: 0) |> result.unwrap(last) }
}

fn settled_with(
  results: fn() -> Result(Nil, ports.MeterError),
  timer: ports.Timer,
  inbox: Subject(String),
) -> handler.Completion {
  let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let meter =
    ports.Meter(..meter, settle: fn(_, _) {
      process.send(inbox, "settle")
      results()
    })
  let assert Ok(completion) =
    handler.handle(
      meter,
      empty_answers(inbox),
      fake_provider(inbox, Ok(answer())),
      policy(620_000),
      timer,
      allowed_route(),
      command("model-a"),
      go_on: fn() { True },
    )
  completion
}

fn pauses_of(calls: List(String)) -> List(Int) {
  use pauses, call <- list.fold_right(calls, [])
  case call {
    "sleep " <> ms -> {
      let assert Ok(pause) = int.parse(ms)
      [pause, ..pauses]
    }
    _ -> pauses
  }
}

/// An old hub locks the budget and the totals in the other order, so during an
/// upgrade a settlement can lose a deadlock. The answer is paid: it is settled
/// again, after pauses that grow and differ between two hubs.
pub fn a_settlement_that_could_not_be_stored_is_tried_again_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let busy = Error(ports.MeterUnavailable)
  let completion =
    settled_with(
      one_by_one([busy, busy, busy], Ok(Nil)),
      fake_timer(inbox),
      inbox,
    )
  let cost_micro = domain.cost_micro(allowed_route(), 5, 7, domain.no_cache)
  assert completion.billing == billing.Charged(cost_micro:)
  let made = calls(inbox)
  assert list.count(made, fn(call) { call == "settle" }) == 4
  assert list.count(made, fn(call) { call == "send" }) == 1
  let assert [first, second, third] = pauses_of(made)
  assert first >= 50 && first < 100
  assert second >= 100 && second < 200
  assert third >= 200 && third < 400
}

/// A store that stays away holds the answer back for some seconds only, also
/// when each try takes long by itself.
pub fn a_settlement_is_not_tried_for_long_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let busy = fn() { Error(ports.MeterUnavailable) }
  // The send reads the clock first, then the settlement before each try.
  let clock = one_by_one([0, 0, 2000, 4000], 6000)
  let timer = ports.Timer(..fake_timer(inbox), now_ms: clock)
  let completion = settled_with(busy, timer, inbox)
  let assert billing.Held(reason: billing.NotRecorded(_), ..) =
    completion.billing
  let made = calls(inbox)
  assert list.count(made, fn(call) { call == "settle" }) == 3
  assert list.length(pauses_of(made)) == 2
}

/// The clock stands before the end, and the pause would end after it.
pub fn no_try_begins_after_the_end_of_the_window_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let busy = fn() { Error(ports.MeterUnavailable) }
  let clock = one_by_one([0, 0, 0, 0, 4801], 4801)
  let timer = ports.Timer(..fake_timer(inbox), now_ms: clock)
  let completion = settled_with(busy, timer, inbox)
  let assert billing.Held(reason: billing.NotRecorded(_), ..) =
    completion.billing
  let made = calls(inbox)
  assert list.count(made, fn(call) { call == "settle" }) == 3
  assert list.length(pauses_of(made)) == 2
}

/// Images would break the byte bound of the price, and a field such as `n`
/// would change what is bought.
pub fn anything_but_text_and_tools_is_refused_before_money_test() -> Nil {
  use refused <- list.each([
    "{\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"image_url\",\"image_url\":{\"url\":\"https://x\"}}]}]}",
    "{\"messages\":[],\"n\":2}",
    "{\"messages\":[{\"role\":\"user\",\"content\":\"a\",\"audio\":{}}]}",
    "{\"messages\":[{\"role\":\"assistant\",\"content\":\"a\",\"reasoning_content\":1}]}",
    "{\"messages\":[{\"role\":\"user\",\"content\":\"a\",\"reasoning_content\":\"b\"}]}",
    "{\"messages\":[],\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"a.b\",\"description\":\"\",\"parameters\":{}}},{\"type\":\"function\",\"function\":{\"name\":\"a_b\",\"description\":\"\",\"parameters\":{}}}]}",
    "not json",
  ])
  let inbox: Subject(String) = process.new_subject()
  let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let provider = fake_provider(inbox, Ok(answer()))
  let asked = series.Command(..command("model-a"), input: refused)
  assert handle(meter, empty_answers(inbox), provider, allowed_route(), asked)
    == Error(handler.InvalidInput)
  assert calls(inbox) == []
}

fn policy(window_ms: Int) -> retry.Policy {
  let assert Ok(policy) =
    retry.policy(
      max_attempts: 3,
      first_pause_ms: 1000,
      send_ms: 1000,
      window_ms:,
    )
  policy
}

fn fake_timer(inbox: Subject(String)) -> ports.Timer {
  ports.Timer(now_ms: fn() { 0 }, sleep: fn(ms) {
    process.send(inbox, "sleep " <> int.to_string(ms))
  })
}

fn quiet_timer() -> ports.Timer {
  ports.Timer(now_ms: fn() { 0 }, sleep: fn(_) { Nil })
}

/// The tests of the saved answer keep the timer out of the recorded calls:
/// their order is about find, reserve, mark_sent, send, save and settle.
fn handle(
  meter: ports.Meter,
  answers: ports.Answers,
  provider: ports.Provider,
  route: domain.Route,
  command: series.Command,
) -> Result(handler.Completion, handler.Refusal) {
  handler.handle(
    meter,
    answers,
    provider,
    policy(620_000),
    quiet_timer(),
    route,
    command,
    go_on: fn() { True },
  )
}

/// Same meter, but every call also names the request id it was made under.
fn recording_meter(
  inbox: Subject(String),
  reserve_result: Result(Nil, ports.MeterError),
  mark_sent_result: Result(Nil, ports.MeterError),
  settle_result: Result(Nil, ports.MeterError),
) -> ports.Meter {
  ports.Meter(
    reserve: fn(request) {
      process.send(inbox, "reserve " <> request.request_id)
      reserve_result
    },
    mark_sent: fn(request_id, _) {
      process.send(inbox, "mark_sent " <> request_id)
      mark_sent_result
    },
    settle: fn(request_id, _usage) {
      process.send(inbox, "settle " <> request_id)
      settle_result
    },
    sent_age_ms: fn(_) { Ok(0) },
  )
}

/// Every attempt is saved under its own request id, and the caller's key is
/// looked up first.
fn recording_answers(inbox: Subject(String)) -> ports.Answers {
  ports.Answers(
    find: fn(request_id) {
      process.send(inbox, "find " <> request_id)
      Ok(None)
    },
    save: fn(request_id, _saved) {
      process.send(inbox, "save " <> request_id)
      Ok(Nil)
    },
  )
}

fn refused(
  status: Int,
  wait: domain.Wait,
) -> Result(domain.Answer, ports.Interrupted) {
  Error(ports.Interrupted(failure: domain.Refused(status:, wait:)))
}

fn lost(code: String) -> Result(domain.Answer, ports.Interrupted) {
  Error(ports.Interrupted(failure: domain.Lost(code:)))
}

fn accepted() -> Result(domain.Answer, ports.Interrupted) {
  Ok(answer())
}

/// A provider that gives its answers in the given order and names the id of
/// every send. One answer more than the scripted refusals is expected.
fn scripted_provider(
  inbox: Subject(String),
  replies: List(Result(domain.Answer, ports.Interrupted)),
) -> ports.Provider {
  let rest: Subject(Result(domain.Answer, ports.Interrupted)) =
    process.new_subject()
  list.each(replies, fn(reply) { process.send(rest, reply) })
  ports.Provider(send: fn(request) {
    process.send(inbox, "send " <> request.request_id)
    let assert Ok(reply) = process.receive(rest, within: 0)
    reply
  })
}

/// A temporary refusal is sent again under the next id: a new reservation, a
/// new send and a pause before it; the retries are named on the answer, and
/// every answer is saved under the id of its attempt.
pub fn retries_get_their_own_ids_and_growing_pauses_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let meter = recording_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let route = allowed_route()
  let provider =
    scripted_provider(inbox, [
      refused(429, domain.NotAsked),
      refused(429, domain.NotAsked),
      accepted(),
    ])
  assert handler.handle(
      meter,
      recording_answers(inbox),
      provider,
      policy(620_000),
      fake_timer(inbox),
      route,
      command("model-a"),
      go_on: fn() { True },
    )
    == Ok(
      handler.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: billing.Charged(cost_micro: domain.cost_micro(
          route,
          5,
          7,
          domain.no_cache,
        )),
        save_failure: None,
        retries: ["http_429", "http_429"],
      ),
    )
  assert calls(inbox)
    == [
      "find r-1", "reserve r-1", "mark_sent r-1", "send r-1", "sleep 1000",
      "reserve r-1/2", "mark_sent r-1/2", "send r-1/2", "sleep 2000",
      "reserve r-1/3", "mark_sent r-1/3", "send r-1/3", "save r-1/3",
      "settle r-1/3",
    ]
}

/// The caller may lose interest during the pause: then nothing more is reserved
/// or sent. The first send needs no such question.
pub fn a_repeat_asks_the_caller_after_the_pause_test() -> Nil {
  use #(answers, result, last_calls) <- list.each([
    #([False], handler.OutcomeUnknown(code: "http_429", retries: []), [
      "sleep 1000",
      "go_on",
    ]),
    #(
      [True, False],
      handler.OutcomeUnknown(code: "http_503", retries: ["http_429"]),
      [
        "sleep 1000", "go_on", "reserve r-1/2", "mark_sent r-1/2", "send r-1/2",
        "sleep 2000", "go_on",
      ],
    ),
  ])
  let inbox: Subject(String) = process.new_subject()
  let rest: Subject(Bool) = process.new_subject()
  list.each(answers, process.send(rest, _))
  let provider =
    scripted_provider(inbox, [
      refused(429, domain.NotAsked),
      refused(503, domain.NotAsked),
      accepted(),
    ])
  assert handler.handle(
      recording_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil)),
      recording_answers(inbox),
      provider,
      policy(620_000),
      fake_timer(inbox),
      allowed_route(),
      command("model-a"),
      go_on: fn() {
        process.send(inbox, "go_on")
        let assert Ok(answer) = process.receive(rest, within: 0)
        answer
      },
    )
    == Error(result)
  assert calls(inbox)
    == ["find r-1", "reserve r-1", "mark_sent r-1", "send r-1", ..last_calls]
}

/// A permanent refusal is not repeated.
pub fn a_permanent_refusal_is_sent_once_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let meter = recording_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let provider =
    scripted_provider(inbox, [refused(401, domain.NotAsked), accepted()])
  assert handler.handle(
      meter,
      recording_answers(inbox),
      provider,
      policy(620_000),
      fake_timer(inbox),
      allowed_route(),
      command("model-a"),
      go_on: fn() { True },
    )
    == Error(handler.OutcomeUnknown(code: "http_401", retries: []))
  assert calls(inbox)
    == ["find r-1", "reserve r-1", "mark_sent r-1", "send r-1"]
}

/// An answer that may have been made and paid for is never asked again.
pub fn a_lost_answer_is_sent_once_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let meter = recording_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let provider = scripted_provider(inbox, [lost("timeout"), accepted()])
  assert handler.handle(
      meter,
      recording_answers(inbox),
      provider,
      policy(620_000),
      fake_timer(inbox),
      allowed_route(),
      command("model-a"),
      go_on: fn() { True },
    )
    == Error(handler.OutcomeUnknown(code: "timeout", retries: []))
  assert calls(inbox)
    == ["find r-1", "reserve r-1", "mark_sent r-1", "send r-1"]
}

/// Three sends of one request at most, whatever the provider keeps answering.
pub fn an_endless_temporary_refusal_stops_after_the_limit_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let meter = recording_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let provider =
    scripted_provider(inbox, [
      refused(503, domain.NotAsked),
      refused(503, domain.NotAsked),
      refused(503, domain.NotAsked),
      accepted(),
    ])
  assert handler.handle(
      meter,
      recording_answers(inbox),
      provider,
      policy(620_000),
      fake_timer(inbox),
      allowed_route(),
      command("model-a"),
      go_on: fn() { True },
    )
    == Error(
      handler.OutcomeUnknown(code: "http_503", retries: ["http_503", "http_503"]),
    )
  assert calls(inbox)
    == [
      "find r-1", "reserve r-1", "mark_sent r-1", "send r-1", "sleep 1000",
      "reserve r-1/2", "mark_sent r-1/2", "send r-1/2", "sleep 2000",
      "reserve r-1/3", "mark_sent r-1/3", "send r-1/3",
    ]
}

/// The second send waits for its own reservation; if the budget is gone, the
/// provider is not called again.
pub fn a_refused_second_reserve_sends_nothing_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let reserves: Subject(Result(Nil, ports.MeterError)) = process.new_subject()
  process.send(reserves, Ok(Nil))
  process.send(reserves, Error(ports.TurnLimitReached))
  let meter =
    ports.Meter(
      reserve: fn(request) {
        process.send(inbox, "reserve " <> request.request_id)
        let assert Ok(result) = process.receive(reserves, within: 0)
        result
      },
      mark_sent: fn(request_id, _) {
        process.send(inbox, "mark_sent " <> request_id)
        Ok(Nil)
      },
      settle: fn(request_id, _usage) {
        process.send(inbox, "settle " <> request_id)
        Ok(Nil)
      },
      sent_age_ms: fn(_) { Ok(0) },
    )
  let provider =
    scripted_provider(inbox, [refused(503, domain.NotAsked), accepted()])
  assert handler.handle(
      meter,
      recording_answers(inbox),
      provider,
      policy(620_000),
      fake_timer(inbox),
      allowed_route(),
      command("model-a"),
      go_on: fn() { True },
    )
    == Error(handler.TurnLimitReached)
  assert calls(inbox)
    == [
      "find r-1", "reserve r-1", "mark_sent r-1", "send r-1", "sleep 1000",
      "reserve r-1/2",
    ]
}

/// A `Retry-After` that leaves no room for the next send stops the series
/// before the pause.
pub fn a_retry_after_longer_than_the_window_sends_once_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let meter = recording_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let provider =
    scripted_provider(inbox, [
      refused(503, domain.AskedMs(2000)),
      accepted(),
    ])
  // 0 elapsed + 2000 asked + 1000 for the send is over the 2000 window.
  assert handler.handle(
      meter,
      recording_answers(inbox),
      provider,
      policy(2000),
      fake_timer(inbox),
      allowed_route(),
      command("model-a"),
      go_on: fn() { True },
    )
    == Error(handler.OutcomeUnknown(code: "http_503", retries: []))
  assert calls(inbox)
    == ["find r-1", "reserve r-1", "mark_sent r-1", "send r-1"]
}

/// An ask longer than our own pause is obeyed.
pub fn a_retry_after_longer_than_the_pause_is_obeyed_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let meter = recording_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let provider =
    scripted_provider(inbox, [
      refused(429, domain.AskedMs(5000)),
      accepted(),
    ])
  assert handler.handle(
      meter,
      recording_answers(inbox),
      provider,
      policy(620_000),
      fake_timer(inbox),
      allowed_route(),
      command("model-a"),
      go_on: fn() { True },
    )
    == Ok(
      handler.Completion(
        route: "model-a",
        model: "model-a",
        output: "hi",
        billing: billing.Charged(cost_micro: domain.cost_micro(
          allowed_route(),
          5,
          7,
          domain.no_cache,
        )),
        save_failure: None,
        retries: ["http_429"],
      ),
    )
  assert calls(inbox)
    == [
      "find r-1", "reserve r-1", "mark_sent r-1", "send r-1", "sleep 5000",
      "reserve r-1/2", "mark_sent r-1/2", "send r-1/2", "save r-1/2",
      "settle r-1/2",
    ]
}

/// A header the adapter could not read stops the series: we do not know how
/// long the provider asked us to wait.
pub fn an_unreadable_retry_after_stops_the_series_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let meter = recording_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let provider =
    scripted_provider(inbox, [
      refused(503, domain.Unreadable),
      accepted(),
    ])
  assert handler.handle(
      meter,
      recording_answers(inbox),
      provider,
      policy(620_000),
      fake_timer(inbox),
      allowed_route(),
      command("model-a"),
      go_on: fn() { True },
    )
    == Error(handler.OutcomeUnknown(code: "http_503", retries: []))
  assert calls(inbox)
    == ["find r-1", "reserve r-1", "mark_sent r-1", "send r-1"]
}

/// The texts of two attempts must not run into one another: each carries the
/// request id of its own attempt.
pub fn each_attempt_shows_its_text_under_its_own_request_id_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let shown = process.new_subject()
  let provider =
    ports.Provider(send: fn(request) {
      let assert Some(show) = request.show
      assert show("text of " <> request.request_id) == Error(ports.NotShown)
      case request.request_id {
        "r-1" -> refused(503, domain.NotAsked)
        _ -> Ok(answer())
      }
    })
  let show = fn(request_id, text) {
    process.send(shown, #(request_id, text))
    Error(ports.NotShown)
  }
  let assert Ok(_) =
    handle(
      fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil)),
      empty_answers(inbox),
      provider,
      allowed_route(),
      series.Command(..command("model-a"), show: Some(show)),
    )
  assert process.receive(shown, within: 0) == Ok(#("r-1", "text of r-1"))
  assert process.receive(shown, within: 0) == Ok(#("r-1/2", "text of r-1/2"))
}

pub fn an_unwatched_request_shows_nothing_test() -> Nil {
  let inbox: Subject(String) = process.new_subject()
  let provider =
    ports.Provider(send: fn(request) {
      assert request.show == None
      Ok(answer())
    })
  let meter = fake_meter(inbox, Ok(Nil), Ok(Nil), Ok(Nil))
  let assert Ok(_) =
    handle(
      meter,
      empty_answers(inbox),
      provider,
      allowed_route(),
      command("model-a"),
    )
  Nil
}
