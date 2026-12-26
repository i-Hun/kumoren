//// A request that was marked sent and has no saved answer: the hub died
//// between the send and the settlement, or the send is still running. No
//// database.

import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{None}
import models/complete/billing
import models/complete/handler
import models/complete/retry
import models/complete/series
import models/domain
import models/ports

const input = "{\"messages\":[]}"

/// `send_ms` of the policy below plus the margin of 5000 ms.
const longest_send_ms = 6000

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

/// The given request ids were sent this long ago; every other id is new.
fn meter(inbox: Subject(String), sent: List(#(String, Int))) -> ports.Meter {
  ports.Meter(
    reserve: fn(request) {
      process.send(inbox, "reserve " <> request.request_id)
      Ok(Nil)
    },
    mark_sent: fn(id, _) {
      process.send(inbox, "mark_sent " <> id)
      case list.key_find(sent, id) {
        Ok(_) -> Error(ports.AlreadyRequested)
        Error(Nil) -> Ok(Nil)
      }
    },
    settle: fn(id, _) {
      process.send(inbox, "settle " <> id)
      Ok(Nil)
    },
    sent_age_ms: fn(id) {
      case list.key_find(sent, id) {
        Ok(age) -> Ok(age)
        Error(Nil) -> Error(ports.MeterRefused("unknown request"))
      }
    },
  )
}

fn answers(
  inbox: Subject(String),
  saved: List(#(String, ports.SavedAnswer)),
) -> ports.Answers {
  ports.Answers(
    find: fn(id) {
      process.send(inbox, "find " <> id)
      Ok(option.from_result(list.key_find(saved, id)))
    },
    save: fn(id, _) {
      process.send(inbox, "save " <> id)
      Ok(Nil)
    },
  )
}

fn saved(digest: String) -> ports.SavedAnswer {
  ports.SavedAnswer(
    input_digest: digest,
    model: "model-a",
    output: "hi",
    input_tokens: 5,
    output_tokens: 7,
    cache: domain.no_cache,
    input_bytes: 0,
    route: "model-a",
  )
}

fn complete(
  inbox: Subject(String),
  meter: ports.Meter,
  answers: ports.Answers,
  refusals: Int,
) -> Result(handler.Completion, handler.Refusal) {
  let assert Ok(policy) =
    retry.policy(
      max_attempts: 3,
      first_pause_ms: 1,
      send_ms: 1000,
      window_ms: 620_000,
    )
  let left: Subject(Nil) = process.new_subject()
  int.range(from: 0, to: refusals, with: Nil, run: fn(_, _) {
    process.send(left, Nil)
  })
  let provider =
    ports.Provider(send: fn(request) {
      process.send(inbox, "send " <> request.request_id)
      case process.receive(left, within: 0) {
        Ok(Nil) ->
          Error(
            ports.Interrupted(failure: domain.Refused(
              status: 429,
              wait: domain.NotAsked,
            )),
          )
        Error(Nil) -> Ok(answer())
      }
    })
  handler.handle(
    meter,
    answers,
    provider,
    policy,
    ports.Timer(now_ms: fn() { 0 }, sleep: fn(_) { Nil }),
    allowed_route(),
    series.Command(
      spare: None,
      request_id: "r",
      turn_id: "t",
      account: "a",
      period: "2026-12",
      route: "model-a",
      input: input,
      image: fn(_) { Error(ports.UnknownImage) },
      turn_limit_micro: 1_000_000,
      turn_request_limit: 12,
      show: None,
    ),
    go_on: fn() { True },
  )
}

fn completion(retries: List(String)) -> handler.Completion {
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
    retries:,
  )
}

fn calls(inbox: Subject(String)) -> List(String) {
  case process.receive(inbox, within: 0) {
    Ok(call) -> [call, ..calls(inbox)]
    Error(Nil) -> []
  }
}

pub fn a_young_send_without_an_answer_may_still_answer_test() -> Nil {
  let inbox = process.new_subject()
  let meter = meter(inbox, [#("r", longest_send_ms)])
  assert complete(inbox, meter, answers(inbox, []), 0)
    == Error(handler.AlreadyRequested)
  assert calls(inbox) == ["find r", "reserve r", "mark_sent r"]
}

/// Maintenance returned the money of `r`, which was never sent.
pub fn a_released_request_is_sent_under_the_next_id_test() -> Nil {
  let inbox = process.new_subject()
  let new = meter(inbox, [])
  let meter =
    ports.Meter(..new, mark_sent: fn(id, in_time) {
      case id {
        "r" -> Error(ports.AlreadyReleased)
        _ -> new.mark_sent(id, in_time)
      }
    })
  assert complete(inbox, meter, answers(inbox, []), 0)
    == Ok(completion(["released"]))
  assert calls(inbox)
    == [
      "find r", "reserve r", "find r/2", "reserve r/2", "mark_sent r/2",
      "send r/2", "save r/2", "settle r/2",
    ]
}

pub fn an_old_settled_send_without_a_saved_answer_is_not_abandoned_test() -> Nil {
  let inbox = process.new_subject()
  let original = meter(inbox, [#("r", longest_send_ms + 1)])
  let settled =
    ports.Meter(..original, mark_sent: fn(id, in_time) {
      case id {
        "r" -> Error(ports.AlreadySettled)
        _ -> original.mark_sent(id, in_time)
      }
    })
  assert complete(inbox, settled, answers(inbox, []), 0)
    == Error(handler.AlreadyRequested)
  assert !list.contains(calls(inbox), "reserve r/2")
}

/// The first reservation is neither settled nor released.
pub fn an_abandoned_send_is_followed_by_one_under_the_next_id_test() -> Nil {
  let inbox = process.new_subject()
  let meter = meter(inbox, [#("r", longest_send_ms + 1)])
  assert complete(inbox, meter, answers(inbox, []), 0)
    == Ok(completion(["no_answer"]))
  assert calls(inbox)
    == [
      "find r", "reserve r", "mark_sent r", "find r/2", "reserve r/2",
      "mark_sent r/2", "send r/2", "save r/2", "settle r/2",
    ]
}

pub fn a_saved_answer_of_a_later_id_is_replayed_test() -> Nil {
  let inbox = process.new_subject()
  let meter = meter(inbox, [#("r", longest_send_ms + 1)])
  let answers = answers(inbox, [#("r/2", saved(domain.digest(input)))])
  assert complete(inbox, meter, answers, 0) == Ok(completion(["no_answer"]))
  assert calls(inbox)
    == ["find r", "reserve r", "mark_sent r", "find r/2", "settle r/2"]
}

pub fn a_saved_answer_of_a_later_id_with_another_input_is_refused_test() -> Nil {
  let inbox = process.new_subject()
  let meter = meter(inbox, [#("r", longest_send_ms + 1)])
  let answers = answers(inbox, [#("r/2", saved("another"))])
  assert complete(inbox, meter, answers, 0) == Error(handler.RequestIdReused)
}

pub fn a_young_later_id_may_still_answer_test() -> Nil {
  let inbox = process.new_subject()
  let meter = meter(inbox, [#("r", longest_send_ms + 1), #("r/2", 10)])
  assert complete(inbox, meter, answers(inbox, []), 0)
    == Error(handler.AlreadyRequested)
  assert !list.contains(calls(inbox), "send r/2")
}

/// Skipped ids are not sends of this call: the provider may still refuse it
/// twice and answer the third time.
pub fn abandoned_ids_do_not_use_up_the_attempts_test() -> Nil {
  let inbox = process.new_subject()
  let meter =
    meter(inbox, [
      #("r", longest_send_ms + 1),
      #("r/2", longest_send_ms + 1),
    ])
  assert complete(inbox, meter, answers(inbox, []), 2)
    == Ok(completion(["no_answer", "no_answer", "http_429", "http_429"]))
  assert list.filter(calls(inbox), fn(call) {
      list.contains(["send r/3", "send r/4", "send r/5"], call)
    })
    == ["send r/3", "send r/4", "send r/5"]
}
