//// A request that names images: what it costs at most, and what is refused
//// before any money is reserved.

import gleam/bit_array
import gleam/dict
import gleam/erlang/process.{type Subject}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import models/complete/handler
import models/complete/retry
import models/complete/series
import models/domain
import models/input as model_input
import models/ports

const png = ports.Image("image/png", <<0x89, "PNG":utf8>>)

fn blind_route() -> domain.Route {
  let assert Ok(route) =
    domain.route(
      name: "model-a",
      price_version: "v1",
      input_price: 1_000_000,
      output_price: 1_000_000,
      max_output_tokens: 100,
    )
  route
}

fn seeing_route() -> domain.Route {
  let assert Ok(route) = domain.seeing(blind_route(), 1500)
  route
}

fn name(letter: String) -> String {
  string.repeat(letter, 64)
}

fn input(images: List(String)) -> String {
  let results =
    list.map(images, fn(image) {
      "{\"role\":\"tool\",\"tool_call_id\":\"c\",\"content\":\"ok\",\"image\":\""
      <> image
      <> "\"}"
    })
  "{\"messages\":[" <> string.join(results, ",") <> "]}"
}

fn answer() -> domain.Answer {
  domain.Answer(
    "model-a",
    "hi",
    input_tokens: 5,
    output_tokens: 7,
    cache: domain.no_cache,
  )
}

/// Runs one request of a turn that has the images `a` and `b`, and gives the
/// outcome with everything that was reserved, looked up and sent.
fn run(
  route: domain.Route,
  input: String,
  reserve: Result(Nil, ports.MeterError),
  saved: option.Option(ports.SavedAnswer),
) -> #(
  Result(handler.Completion, handler.Refusal),
  List(String),
  List(Int),
  List(ports.Request),
) {
  let seen: Subject(String) = process.new_subject()
  let maxima: Subject(Int) = process.new_subject()
  let sent: Subject(ports.Request) = process.new_subject()
  let meter =
    ports.Meter(
      reserve: fn(request) {
        process.send(seen, "reserve")
        process.send(maxima, request.maximum_micro)
        reserve
      },
      mark_sent: fn(_, _) { Ok(Nil) },
      settle: fn(_, _) { Ok(Nil) },
      sent_age_ms: fn(_) { Ok(0) },
    )
  let answers =
    ports.Answers(find: fn(_) { Ok(saved) }, save: fn(_, _) { Ok(Nil) })
  let provider =
    ports.Provider(send: fn(request) {
      process.send(sent, request)
      Ok(answer())
    })
  let assert Ok(policy) =
    retry.policy(
      max_attempts: 1,
      first_pause_ms: 1,
      send_ms: 1000,
      window_ms: 10_000,
    )
  let known = [name("a"), name("b")]
  let outcome =
    handler.handle(
      meter,
      answers,
      provider,
      policy,
      ports.Timer(now_ms: fn() { 0 }, sleep: fn(_) { Nil }),
      route,
      series.Command(
        spare: None,
        request_id: "r",
        turn_id: "t",
        account: "a",
        period: "p",
        route: "model-a",
        input:,
        image: fn(name) {
          process.send(seen, "image")
          case name == string.repeat("d", 64), list.contains(known, name) {
            True, _ -> Error(ports.ImagesUnavailable("down"))
            False, True -> Ok(png)
            False, False -> Error(ports.UnknownImage)
          }
        },
        turn_limit_micro: 1_000_000,
        turn_request_limit: 12,
        show: None,
      ),
      go_on: fn() { True },
    )
  #(outcome, received(seen), received(maxima), received(sent))
}

fn received(subject: Subject(a)) -> List(a) {
  case process.receive(subject, within: 0) {
    Ok(item) -> [item, ..received(subject)]
    Error(Nil) -> []
  }
}

pub fn every_image_adds_its_tokens_to_the_maximum_test() -> Nil {
  let route = seeing_route()
  let asked = input([name("a"), name("b")])
  let #(outcome, seen, maxima, sent) = run(route, asked, Ok(Nil), None)
  let assert Ok(_) = outcome
  assert seen == ["image", "image", "reserve"]
  // A price of one microdollar for a token: bytes, two images, the room for the
  // template and the output.
  assert maxima == [bit_array.byte_size(<<asked:utf8>>) + 2 * 1500 + 1024 + 100]
  let assert [request] = sent
  assert model_input.text(request.input) == asked
  assert request.images
    == dict.from_list([#(name("a"), png), #(name("b"), png)])
}

pub fn a_budget_too_small_for_the_image_sends_nothing_test() -> Nil {
  let #(outcome, _, _, sent) =
    run(seeing_route(), input([name("a")]), Error(ports.BudgetExhausted), None)
  assert outcome == Error(handler.BudgetExhausted)
  assert sent == []
}

pub fn an_image_that_cannot_be_sent_reserves_nothing_test() -> Nil {
  use #(route, images, refusal, asked) <- list.each([
    #(blind_route(), [name("a")], handler.ImagesNotAllowed, []),
    #(seeing_route(), [name("c")], handler.UnknownImage, ["image"]),
    #(seeing_route(), [name("a"), name("c")], handler.UnknownImage, [
      "image", "image",
    ]),
    #(seeing_route(), [name("d")], handler.ImagesUnavailable("down"), ["image"]),
    #(seeing_route(), [name("a"), name("a")], handler.InvalidInput, []),
  ])
  let #(outcome, seen, _, sent) = run(route, input(images), Ok(Nil), None)
  assert outcome == Error(refusal)
  assert seen == asked
  assert sent == []
}

/// The saved answer is found by the input, which holds only the name. It is
/// given even when the model has lost its images since.
pub fn a_replay_reads_no_image_test() -> Nil {
  let asked = input([name("a")])
  let saved =
    ports.SavedAnswer(
      input_digest: domain.digest(asked),
      model: "model-a",
      output: "saved",
      input_tokens: 5,
      output_tokens: 7,
      cache: domain.no_cache,
      input_bytes: 0,
      route: "model-a",
    )
  use route <- list.each([seeing_route(), blind_route()])
  let #(outcome, seen, _, sent) = run(route, asked, Ok(Nil), Some(saved))
  let assert Ok(handler.Completion(output: "saved", ..)) = outcome
  assert seen == []
  assert sent == []
}

pub fn an_image_needs_a_bound_test() -> Nil {
  assert domain.image_tokens(blind_route()) == 0
  assert domain.image_tokens(seeing_route()) == 1500
  assert domain.seeing(blind_route(), 0)
    == Error(domain.InvalidField("image_tokens"))
}
