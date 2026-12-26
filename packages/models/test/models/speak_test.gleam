//// Speech: what is paid for a text that is read aloud, and its adapter against
//// a fake server that speaks real HTTP on this computer.

import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process.{type Subject}
import gleam/http/response
import gleam/int
import gleam/list
import gleam/string
import mist
import model_media
import models
import models/ports

/// Microdollars per million characters.
const price = 15_000_000

type Step {
  Reserved(maximum_micro: Int)
  Sent
  Settled(characters: Int, cost_micro: Int)
}

fn meter(
  steps: Subject(Step),
  reserving: Result(Nil, ports.MeterError),
) -> models.Meter {
  ports.Meter(
    reserve: fn(request) {
      process.send(steps, Reserved(request.maximum_micro))
      reserving
    },
    mark_sent: fn(_, _) {
      process.send(steps, Sent)
      Ok(Nil)
    },
    settle: fn(_, used) {
      process.send(steps, Settled(used.input_tokens, used.cost_micro))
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

fn speak(
  meter: models.Meter,
  speaker: model_media.Speaker,
  text: String,
) -> Result(model_media.Speech, model_media.Refusal) {
  model_media.speak(
    meter,
    speaker,
    request_id: "speech-1",
    turn_id: "turn-1",
    account: "local",
    period: "all",
    text:,
  )
}

fn fake(answer: Result(BitArray, models.Interrupted)) -> model_media.Speaker {
  let assert Ok(speaker) =
    model_media.speaker(
      model: "reader",
      price_version: "test-1",
      character_price: price,
      send: fn(_) { answer },
    )
  speaker
}

pub fn a_text_is_paid_by_its_characters_test() -> Nil {
  let steps = process.new_subject()
  // 4 characters of 15 microdollars each; the accent is a code point.
  let spoken = speak(meter(steps, Ok(Nil)), fake(Ok(<<"mp3">>)), "o\u{301}ui")
  let assert Ok(model_media.Speech(sound: <<"mp3">>, ..)) = spoken
  assert made(steps) == [Reserved(60), Sent, Settled(4, 60)]
}

pub fn without_money_nothing_is_read_test() -> Nil {
  let steps = process.new_subject()
  let full = meter(steps, Error(ports.TeamLimitReached))
  assert speak(full, fake(Ok(<<"mp3">>)), "a")
    == Error(model_media.LimitReached)
  assert made(steps) == [Reserved(15)]
}

pub fn an_empty_or_long_text_costs_nothing_test() -> Nil {
  let steps = process.new_subject()
  list.each([" ", string.repeat("a", model_media.text_limit + 1)], fn(text) {
    assert speak(meter(steps, Ok(Nil)), fake(Ok(<<"mp3">>)), text)
      == Error(model_media.InvalidRequest)
  })
  assert made(steps) == []
}

pub fn without_sound_the_price_stays_held_test() -> Nil {
  let steps = process.new_subject()
  let paying = meter(steps, Ok(Nil))
  assert speak(paying, fake(Ok(<<>>)), "a")
    == Error(model_media.NoAnswer("invalid_reply"))
  let lost = Error(models.Interrupted(models.Lost("timeout")))
  assert speak(paying, fake(lost), "a")
    == Error(model_media.NoAnswer("timeout"))
  assert made(steps) == [Reserved(15), Sent, Reserved(15), Sent]
}

pub fn the_adapter_asks_for_mp3_test() -> Nil {
  let got = process.new_subject()
  let port = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(request) {
      let assert Ok(request) = mist.read_body(request, 100_000)
      let assert Ok(body) = bit_array.to_string(request.body)
      process.send(got, #(request.path, body))
      response.new(200)
      |> response.set_body(mist.Bytes(bytes_tree.from_string("sound")))
    })
    |> mist.bind("127.0.0.1")
    |> mist.port(0)
    |> mist.after_start(fn(bound, _, _) { process.send(port, bound) })
    |> mist.start
  let assert Ok(bound) = process.receive(port, within: 2000)
  let assert Ok(speaker) =
    model_media.openai_speaker(
      url: "http://127.0.0.1:" <> int.to_string(bound) <> "/v1",
      key: "speech-key",
      model: "reader",
      voice: "alloy",
      price_version: "test-1",
      character_price: price,
      timeout_ms: 2000,
    )
  let assert Ok(speech) =
    speak(meter(process.new_subject(), Ok(Nil)), speaker, "Hi")
  assert speech.sound == <<"sound">>
  assert process.receive(got, within: 100)
    == Ok(#(
      "/v1/audio/speech",
      "{\"model\":\"reader\",\"voice\":\"alloy\",\"input\":\"Hi\",\"response_format\":\"mp3\"}",
    ))
}
