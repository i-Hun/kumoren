import gleam/erlang/process.{type Subject}
import gleam/list
import gleam/option.{type Option, None, Some}
import models
import models/ports

const input =
  "{\"messages\":[{\"role\":\"tool\",\"tool_call_id\":\"a\",\"content\":\"already done\"}]}"

fn route(name: String, price: Int) -> models.Route {
  let assert Ok(route) = models.route(name, "v1", price, price, 100)
  route
}

fn policy() -> models.Policy {
  let assert Ok(policy) = models.retry_policy(3, 1, 10, 100)
  policy
}

type Run {
  Run(
    primary: models.Provider,
    spare: models.Provider,
    meter: ports.Meter,
    answers: ports.Answers,
    timer: ports.Timer,
    go_on: fn() -> Bool,
    show: Option(fn(String, String) -> Result(Nil, models.NotShown)),
    sends: Subject(String),
    saves: Subject(#(String, ports.SavedAnswer)),
    charges: Subject(#(String, ports.Usage)),
  )
}

fn temporary(status: Int) -> Result(models.Answer, models.Interrupted) {
  Error(models.Interrupted(models.Refused(status, models.NotAsked)))
}

fn setup() -> Run {
  let sends = process.new_subject()
  let saves = process.new_subject()
  let charges = process.new_subject()
  Run(
    primary: models.provider(fn(request) {
      assert request.input == input
      process.send(sends, request.request_id)
      case request.request_id {
        "t/model-2/2" -> temporary(503)
        _ -> temporary(429)
      }
    }),
    spare: models.provider(fn(request) {
      assert request.input == input
      assert request.route == "other"
      process.send(sends, request.request_id)
      Ok(models.Answer("other", "done", 10, 2, 0, 0))
    }),
    meter: ports.Meter(
      reserve: fn(order) {
        assert order.turn_id == "t"
        case order.route {
          "other" -> {
            assert order.turn_request_limit == 8
            assert order.turn_limit_micro == 50_000
            assert order.maximum_micro
              == models.maximum_micro(route("other", 3_000_000), input, 0)
          }
          _ -> {
            assert order.route == "main"
          }
        }
        Ok(Nil)
      },
      mark_sent: fn(_, _) { Ok(Nil) },
      settle: fn(id, usage) { Ok(process.send(charges, #(id, usage))) },
      sent_age_ms: fn(_) { Ok(0) },
    ),
    answers: ports.Answers(find: fn(_) { Ok(None) }, save: fn(id, answer) {
      Ok(process.send(saves, #(id, answer)))
    }),
    timer: ports.Timer(fn() { 0 }, fn(_) { Nil }),
    go_on: fn() { True },
    show: None,
    sends:,
    saves:,
    charges:,
  )
}

fn spare(fixture: Run) -> models.Spare {
  models.spare(
    route("other", 3_000_000),
    fixture.spare,
    policy(),
    8192,
    50_000,
    8,
    False,
  )
}

fn run(fixture: Run) -> Result(models.Completion, models.Refusal) {
  call(fixture, Some(spare(fixture)), input)
}

fn call(
  fixture: Run,
  spare: Option(models.Spare),
  input: String,
) -> Result(models.Completion, models.Refusal) {
  models.complete(
    fixture.meter,
    fixture.answers,
    fixture.primary,
    policy(),
    fixture.timer,
    route("main", 1_000_000),
    spare:,
    request_id: "t/model-2",
    turn_id: "t",
    account: "local",
    period: "all",
    route: "main",
    input:,
    image: fn(_) { Error(models.unknown_image) },
    turn_limit_micro: 100_000,
    turn_request_limit: 12,
    show: fixture.show,
    go_on: fixture.go_on,
  )
}

fn drain(subject: Subject(a)) -> List(a) {
  case process.receive(subject, 0) {
    Ok(value) -> [value, ..drain(subject)]
    Error(Nil) -> []
  }
}

pub fn exhausted_refusals_buy_one_spare_and_replay_only_its_charge_test() -> Nil {
  let fixture = setup()
  let assert Ok(answer) = run(fixture)
  assert answer.model == "other"
  assert answer.billing == models.Charged(36)
  let id = "t/model-2/spare"
  assert drain(fixture.sends) == ["t/model-2", "t/model-2/2", "t/model-2/3", id]
  let assert [#(saved_id, saved)] = drain(fixture.saves)
  assert saved_id == id
  assert saved.route == "other"
  let assert [#(charged_id, usage)] = drain(fixture.charges)
  assert charged_id == id
  assert usage.model_actual == "other"
  assert usage.cost_micro == 36
  let answers =
    ports.Answers(..fixture.answers, find: fn(key) {
      Ok(option.from_result(list.key_find([#(id, saved)], key)))
    })
  let assert Ok(replayed) = run(Run(..fixture, answers:))
  assert replayed.output == "done"
  assert drain(fixture.sends) == []
  assert drain(fixture.charges) == [#(id, usage)]
  let replay = Run(..fixture, answers:)
  assert call(replay, Some(spare(replay)), "{\"messages\":[]}")
    == Error(models.RequestIdReused)
  assert drain(fixture.sends) == []
  assert drain(fixture.charges) == []
}

const attempts = ["t/model-2", "t/model-2/2", "t/model-2/3"]

pub fn with_http(
  primary: models.Provider,
) -> Result(models.Completion, models.Refusal) {
  let fixture = setup()
  let result = run(Run(..fixture, primary:))
  assert drain(fixture.sends) == []
  assert drain(fixture.charges) == []
  result
}

pub fn a_lock_wait_cannot_start_a_late_spare_test() -> Nil {
  use during_reserve <- list.each([True, False])
  let fixture = setup()
  let clock = process.new_subject()
  let advance = fn(id, reserve) {
    case id == "t/model-2/spare" && reserve == during_reserve {
      True -> process.send(clock, 91)
      False -> Nil
    }
    Ok(Nil)
  }
  let meter =
    ports.Meter(
      ..fixture.meter,
      reserve: fn(order: ports.Reserve) { advance(order.request_id, True) },
      mark_sent: fn(id, in_time) {
        case in_time {
          None -> Ok(Nil)
          Some(fits) ->
            case fits() {
              True -> advance(id, False)
              False -> Error(ports.AdmissionDenied("model_window_expired"))
            }
        }
      },
    )
  let timer =
    ports.Timer(..fixture.timer, now_ms: fn() {
      case process.receive(clock, 0) {
        Ok(time) -> {
          process.send(clock, time)
          time
        }
        Error(Nil) -> 0
      }
    })
  let result = run(Run(..fixture, timer:, meter:))
  assert drain(fixture.sends) == attempts
  assert result == Error(models.AdmissionDenied("model_window_expired"))
  assert drain(fixture.charges) == []
  assert drain(fixture.saves) == []
}

pub fn only_explicit_temporary_refusals_authorize_a_spare_test() -> Nil {
  use failure <- list.each([
    models.Lost("http_503"),
    models.Lost("timeout"),
    models.Unusable("tls"),
    models.Refused(401, models.NotAsked),
    models.Refused(403, models.NotAsked),
    models.Refused(408, models.NotAsked),
    models.Refused(502, models.NotAsked),
    models.Refused(504, models.NotAsked),
    models.Refused(429, models.Unreadable),
    models.Refused(503, models.AskedMs(200)),
  ])
  let fixture = setup()
  let primary =
    models.provider(fn(request) {
      process.send(fixture.sends, request.request_id)
      Error(models.Interrupted(failure))
    })
  let assert Error(models.OutcomeUnknown(_, [])) = run(Run(..fixture, primary:))
  assert drain(fixture.sends) == ["t/model-2"]
}

pub fn even_an_earlier_transport_failure_rules_out_switching_test() -> Nil {
  let fixture = setup()
  let primary =
    models.provider(fn(request) {
      process.send(fixture.sends, request.request_id)
      case request.request_id {
        "t/model-2" -> Error(models.Interrupted(models.NotConnected))
        _ -> temporary(503)
      }
    })
  let assert Error(models.OutcomeUnknown("http_503", _)) =
    run(Run(..fixture, primary:))
  assert drain(fixture.sends) == attempts
}

pub fn a_partial_answer_is_not_a_refusal_even_when_display_failed_test() -> Nil {
  let fixture = setup()
  let primary =
    models.provider(fn(request) {
      process.send(fixture.sends, request.request_id)
      let assert Some(show) = request.show
      let assert Error(_) = show("part")
      temporary(503)
    })
  let show = Some(fn(_, _) { Error(models.not_shown) })
  assert run(Run(..fixture, primary:, show:))
    == Error(models.OutcomeUnknown("partial_reply", []))
  assert drain(fixture.sends) == ["t/model-2"]
}

pub fn a_spare_is_never_retried_or_chained_test() -> Nil {
  let fixture = setup()
  let spare =
    models.provider(fn(request) {
      process.send(fixture.sends, request.request_id)
      temporary(503)
    })
  let assert Error(models.OutcomeUnknown("http_503", _)) =
    run(Run(..fixture, spare:))
  assert drain(fixture.sends) == list.append(attempts, ["t/model-2/spare"])
}

pub fn no_switch_without_time_context_or_an_independent_route_test() -> Nil {
  let fixture = setup()
  let assert Ok(slow) = models.retry_policy(3, 1, 101, 200)
  use selected <- list.each([
    None,
    Some(models.spare(
      route("main", 1),
      fixture.spare,
      policy(),
      8192,
      50_000,
      8,
      False,
    )),
    Some(models.spare(
      route("other", 1),
      fixture.spare,
      slow,
      8192,
      50_000,
      8,
      False,
    )),
    Some(models.spare(
      route("other", 1),
      fixture.spare,
      policy(),
      1024,
      50_000,
      8,
      False,
    )),
  ])
  let assert Error(models.OutcomeUnknown("http_429", _)) =
    call(fixture, selected, input)
  assert drain(fixture.sends) == attempts
}

pub fn a_stop_before_the_switch_makes_no_new_purchase_test() -> Nil {
  let fixture = setup()
  let live = process.new_subject()
  list.each([True, True, False], process.send(live, _))
  let go_on = fn() { process.receive(live, 0) == Ok(True) }
  let assert Error(models.OutcomeUnknown("http_429", _)) =
    run(Run(..fixture, go_on:))
  assert drain(fixture.sends) == attempts
  assert drain(live) == []
}

pub fn a_budget_or_claim_refusal_keeps_the_spare_unsent_test() -> Nil {
  use #(reason, expected) <- list.each([
    #(ports.BudgetExhausted, models.BudgetExhausted),
    #(ports.TurnRequestsExhausted, models.TurnRequestsExhausted),
    #(ports.AdmissionDenied("claim_lost"), models.AdmissionDenied("claim_lost")),
    #(ports.AdmissionDenied("forbidden"), models.AdmissionDenied("forbidden")),
  ])
  let fixture = setup()
  let meter =
    ports.Meter(..fixture.meter, reserve: fn(order: ports.Reserve) {
      case order.route {
        "other" -> Error(reason)
        _ -> Ok(Nil)
      }
    })
  assert run(Run(..fixture, meter:)) == Error(expected)
  assert drain(fixture.sends) == attempts
  let denied =
    ports.Meter(..fixture.meter, mark_sent: fn(_, _) { Error(reason) })
  assert run(Run(..fixture, meter: denied)) == Error(expected)
  assert drain(fixture.sends) == []
}

pub fn neither_a_paid_primary_nor_an_unsaved_spare_is_bought_again_test() -> Nil {
  let fixture = setup()
  let meter =
    ports.Meter(..fixture.meter, mark_sent: fn(_, _) {
      Error(ports.AlreadySettled)
    })
  assert run(Run(..fixture, meter:)) == Error(models.AlreadyRequested)
  let used =
    models.spare(
      route("other", 3_000_000),
      fixture.spare,
      policy(),
      8192,
      50_000,
      8,
      True,
    )
  assert call(fixture, Some(used), input) == Error(models.AlreadyRequested)
  assert drain(fixture.sends) == []
}

pub fn expected_route_is_independent_of_a_swapped_model_even_on_replay_test() -> Nil {
  use #(expected, actual) <- list.each([#("main", "other"), #("other", "main")])
  let fixture = setup()
  let wrong =
    models.provider(fn(request) {
      process.send(fixture.sends, request.request_id)
      Ok(models.Answer(actual, "wrong", 10, 2, 0, 0))
    })
  let swapped = case expected {
    "main" -> Run(..fixture, primary: wrong)
    _ -> Run(..fixture, spare: wrong)
  }
  let assert Ok(fresh) = run(swapped)
  assert #(fresh.route, fresh.model) == #(expected, actual)
  let assert [#(id, saved)] = drain(fixture.saves)
  let assert [#(paid, usage)] = drain(fixture.charges)
  assert #(paid, usage.model_actual) == #(id, actual)
  let expected_sends = case expected {
    "main" -> ["t/model-2"]
    _ -> list.append(attempts, ["t/model-2/spare"])
  }
  assert drain(fixture.sends) == expected_sends
  let replay = fn(row) {
    let answers =
      ports.Answers(..fixture.answers, find: fn(key) {
        Ok(option.from_result(list.key_find([#(id, row)], key)))
      })
    run(Run(..fixture, answers:))
  }
  let assert Ok(again) = replay(saved)
  assert #(again.route, again.model) == #(expected, actual)
  assert replay(ports.SavedAnswer(..saved, route: actual))
    == Error(models.RequestIdReused)
  assert drain(fixture.sends) == []
}
