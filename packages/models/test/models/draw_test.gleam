//// Image generation: what is paid for an image, and its adapter against a fake
//// server that speaks real HTTP on this computer.

import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process.{type Subject}
import gleam/http/response
import gleam/int
import gleam/list
import gleam/option
import gleam/string
import mist
import model_media
import models
import models/ports

const price = 40_000

const png = <<0x89, "PNG\r\n":utf8, 0x1A, "\n":utf8, "pixels":utf8>>

type Step {
  Reserved(maximum_micro: Int, turn_limit_micro: Int)
  Sent
  Described(String)
  Settled(cost_micro: Int)
}

fn meter(
  steps: Subject(Step),
  reserving: Result(Nil, ports.MeterError),
  sending: Result(Nil, ports.MeterError),
) -> models.Meter {
  ports.Meter(
    reserve: fn(request) {
      process.send(
        steps,
        Reserved(request.maximum_micro, request.turn_limit_micro),
      )
      reserving
    },
    mark_sent: fn(_, _) {
      process.send(steps, Sent)
      sending
    },
    settle: fn(_, used) {
      process.send(steps, Settled(used.cost_micro))
      Ok(Nil)
    },
    sent_age_ms: fn(_) { Ok(0) },
  )
}

fn made(steps: Subject(Step)) -> List(Step) {
  case process.receive(steps, within: 0) {
    Ok(step) -> [step, ..made(steps)]
    Error(Nil) -> []
  }
}

fn draw(
  steps: Subject(Step),
  meter: models.Meter,
  answer: Result(BitArray, models.Interrupted),
  prompt: String,
) -> Result(model_media.Drawing, model_media.Refusal) {
  let assert Ok(drawer) =
    model_media.drawer(
      model: "painter",
      price_version: "test-1",
      image_price: price,
      send: fn(prompt) {
        process.send(steps, Described(prompt))
        answer
      },
    )
  model_media.draw(
    meter,
    drawer,
    request_id: "image-1",
    turn_id: "turn-1",
    account: "local",
    period: "all",
    prompt:,
    turn_limit_micro: 100_000,
    turn_request_limit: 10,
  )
}

pub fn an_image_is_reserved_sent_and_settled_at_its_price_test() -> Nil {
  let steps = process.new_subject()
  let drawn = draw(steps, meter(steps, Ok(Nil), Ok(Nil)), Ok(png), "a fox")
  assert drawn == Ok(model_media.Drawing(png, "png", option.None))
  assert made(steps)
    == [Reserved(price, 100_000), Sent, Described("a fox"), Settled(price)]
}

pub fn without_money_nothing_is_sent_test() -> Nil {
  let steps = process.new_subject()
  let full = meter(steps, Error(ports.PersonLimitReached), Ok(Nil))
  assert draw(steps, full, Ok(png), "a fox") == Error(model_media.LimitReached)
  assert made(steps) == [Reserved(price, 100_000)]
}

pub fn a_request_that_was_sent_is_not_sent_again_test() -> Nil {
  let steps = process.new_subject()
  let again = meter(steps, Ok(Nil), Error(ports.AlreadyRequested))
  assert draw(steps, again, Ok(png), "a fox")
    == Error(model_media.AlreadyRequested)
  assert made(steps) == [Reserved(price, 100_000), Sent]
}

pub fn what_is_no_image_stays_held_and_is_not_given_test() -> Nil {
  let steps = process.new_subject()
  let paying = meter(steps, Ok(Nil), Ok(Nil))
  assert draw(steps, paying, Ok(<<"<html>":utf8>>), "a fox")
    == Error(model_media.NoAnswer("not_an_image"))
  assert made(steps) == [Reserved(price, 100_000), Sent, Described("a fox")]
  let lost = Error(models.Interrupted(models.Lost("timeout")))
  assert draw(steps, paying, lost, "a fox")
    == Error(model_media.NoAnswer("timeout"))
  assert !list.contains(made(steps), Settled(price))
}

pub fn an_empty_or_endless_description_costs_nothing_test() -> Nil {
  let steps = process.new_subject()
  let paying = meter(steps, Ok(Nil), Ok(Nil))
  list.each([" \n", string.repeat("a", 4001)], fn(prompt) {
    assert draw(steps, paying, Ok(png), prompt)
      == Error(model_media.InvalidRequest)
  })
  assert made(steps) == []
}

/// A server that answers every request with this and tells what it got.
fn server(
  status: Int,
  answer: String,
  got: Subject(#(String, String)),
) -> String {
  let port = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(request) {
      let assert Ok(request) = mist.read_body(request, 100_000)
      let assert Ok(body) = bit_array.to_string(request.body)
      process.send(got, #(request.path, body))
      response.new(status)
      |> response.set_body(mist.Bytes(bytes_tree.from_string(answer)))
    })
    |> mist.bind("127.0.0.1")
    |> mist.port(0)
    |> mist.after_start(fn(bound, _, _) { process.send(port, bound) })
    |> mist.start
  let assert Ok(bound) = process.receive(port, within: 2000)
  "http://127.0.0.1:" <> int.to_string(bound) <> "/v1"
}

fn send_to(url: String) -> Result(model_media.Drawing, model_media.Refusal) {
  let steps = process.new_subject()
  let assert Ok(drawer) =
    model_media.openai_drawer(
      url:,
      key: "image-key",
      model: "painter",
      price_version: "test-1",
      image_price: price,
      timeout_ms: 2000,
    )
  model_media.draw(
    meter(steps, Ok(Nil), Ok(Nil)),
    drawer,
    request_id: "image-2",
    turn_id: "turn-1",
    account: "local",
    period: "all",
    prompt: "a \"fox\"",
    turn_limit_micro: 100_000,
    turn_request_limit: 10,
  )
}

pub fn the_adapter_asks_for_one_image_and_reads_it_test() -> Nil {
  let got = process.new_subject()
  let answer =
    "{\"data\":[{\"b64_json\":\""
    <> bit_array.base64_encode(png, True)
    <> "\"}]}"
  let assert Ok(drawing) = send_to(server(200, answer, got))
  assert drawing.content == png
  let assert Ok(#("/v1/images/generations", body)) =
    process.receive(got, within: 100)
  assert body == "{\"model\":\"painter\",\"prompt\":\"a \\\"fox\\\"\",\"n\":1}"
}

pub fn an_address_of_an_image_is_not_fetched_test() -> Nil {
  let got = process.new_subject()
  let answer = "{\"data\":[{\"url\":\"http://127.0.0.1:1/cat.png\"}]}"
  assert send_to(server(200, answer, got))
    == Error(model_media.NoAnswer("invalid_reply"))
  assert send_to(server(400, "{}", got))
    == Error(model_media.NoAnswer("http_400"))
}
