//// The transcriber: what is paid for a recording, and its adapter against a
//// fake server that speaks real HTTP on this computer.

import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process.{type Subject}
import gleam/http/request.{type Request}
import gleam/http/response
import gleam/list
import gleam/string
import mist
import models
import models/ports

/// 1000 microdollars for a second.
const minute_price = 60_000

/// One second of silence.
const second = <<0:size(256_000)>>

type Step {
  Reserved(maximum_micro: Int, turn_limit_micro: Int)
  Sent
  Settled(seconds: Int, cost_micro: Int)
}

fn meter(
  steps: Subject(Step),
  reserving: Result(Nil, ports.MeterError),
  settling: Result(Nil, ports.MeterError),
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
      Ok(Nil)
    },
    settle: fn(_, used) {
      process.send(steps, Settled(used.input_tokens, used.cost_micro))
      settling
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

fn header(stated: Int, rate: Int) -> BitArray {
  <<
    "RIFF",
    { stated + 36 }:little-size(32),
    "WAVEfmt ",
    16:little-size(32),
    1:little-size(16),
    1:little-size(16),
    rate:little-size(32),
    { rate * 2 }:little-size(32),
    2:little-size(16),
    16:little-size(16),
    "data",
    stated:little-size(32),
  >>
}

fn wav(sound: BitArray) -> BitArray {
  bit_array.append(header(bit_array.byte_size(sound), 16_000), sound)
}

fn fake(
  answer: Result(String, models.Interrupted),
  heard: Subject(BitArray),
) -> models.Transcriber {
  let assert Ok(transcriber) =
    models.transcriber(
      model: "whisper-1",
      price_version: "test-1",
      minute_price:,
      send: fn(recording) {
        process.send(heard, recording)
        answer
      },
    )
  transcriber
}

fn ask(
  meter: models.Meter,
  transcriber: models.Transcriber,
  recording: BitArray,
) -> Result(models.Transcript, models.NotTranscribed) {
  models.transcribe(
    meter,
    transcriber,
    request_id: "dictation-1",
    turn_id: "dictation-1",
    account: "local",
    period: "all",
    recording:,
  )
}

pub fn a_recording_is_paid_by_its_length_test() -> Nil {
  let steps = process.new_subject()
  let heard = process.new_subject()
  let transcriber = fake(Ok("Hello"), heard)
  let recording = wav(second)
  assert ask(meter(steps, Ok(Nil), Ok(Nil)), transcriber, recording)
    == Ok(models.Transcript("Hello", models.Charged(1000)))
  assert made(steps) == [Reserved(1000, 1000), Sent, Settled(1, 1000)]
  assert process.receive(heard, within: 0) == Ok(recording)
  // The shortest one is not free.
  let shortest = wav(<<0, 0>>)
  let assert Ok(_) = ask(meter(steps, Ok(Nil), Ok(Nil)), transcriber, shortest)
  assert made(steps) == [Reserved(1, 1), Sent, Settled(1, 1)]
}

pub fn only_the_one_format_is_taken_test() -> Nil {
  let steps = process.new_subject()
  let heard = process.new_subject()
  let ask = ask(meter(steps, Ok(Nil), Ok(Nil)), fake(Ok("Hello"), heard), _)
  let refused = [
    <<"a recording":utf8>>,
    wav(<<>>),
    // Another rate would make the price wrong.
    bit_array.append(header(32_000, 8000), second),
    // The server would hear more than the header says, or less.
    bit_array.append(header(2, 16_000), second),
    bit_array.append(header(64_000, 16_000), second),
  ]
  list.each(refused, fn(recording) {
    assert ask(recording) == Error(models.NotARecording)
  })
  let over = <<0:size({ { models.recording_byte_limit + 1 } * 8 })>>
  assert ask(over) == Error(models.RecordingTooLong)
  assert made(steps) == []
  assert process.receive(heard, within: 0) == Error(Nil)
}

pub fn nothing_is_sent_without_money_test() -> Nil {
  let steps = process.new_subject()
  let heard = process.new_subject()
  let poor = meter(steps, Error(ports.PersonLimitReached), Ok(Nil))
  assert ask(poor, fake(Ok("Hello"), heard), wav(second))
    == Error(models.NotPaid(models.PersonLimitReached))
  assert made(steps) == [Reserved(1000, 1000)]
  assert process.receive(heard, within: 0) == Error(Nil)
}

pub fn without_an_answer_the_price_stays_held_test() -> Nil {
  let steps = process.new_subject()
  let lost = Error(models.Interrupted(models.Lost("timeout")))
  assert ask(
      meter(steps, Ok(Nil), Ok(Nil)),
      fake(lost, process.new_subject()),
      wav(second),
    )
    == Error(models.NoTranscript("timeout"))
  assert made(steps) == [Reserved(1000, 1000), Sent]
}

pub fn a_price_that_is_not_recorded_stays_held_test() -> Nil {
  let steps = process.new_subject()
  let broken = meter(steps, Ok(Nil), Error(ports.MeterUnavailable))
  let assert Ok(models.Transcript(
    "Hello",
    models.Held(1000, models.NotRecorded(_)),
  )) = ask(broken, fake(Ok("Hello"), process.new_subject()), wav(second))
  Nil
}

type Seen {
  Seen(path: String, authorization: String, kind: String, body: BitArray)
}

/// Serves every request with the same status and body.
fn serve(seen: Subject(Seen), status: Int, body: String) -> String {
  let port = process.new_subject()
  let handler = fn(received: Request(mist.Connection)) {
    let assert Ok(read) = mist.read_body(received, 100_000)
    let assert Ok(key) = request.get_header(read, "authorization")
    let assert Ok(kind) = request.get_header(read, "content-type")
    process.send(seen, Seen(read.path, key, kind, read.body))
    response.new(status)
    |> response.set_body(mist.Bytes(bytes_tree.from_string(body)))
  }
  let assert Ok(_) =
    mist.new(handler)
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(number, _, _) { process.send(port, number) })
    |> mist.start
  let assert Ok(number) = process.receive(port, within: 5000)
  "http://127.0.0.1:" <> string.inspect(number) <> "/v1"
}

fn real(url: String) -> models.Transcriber {
  let assert Ok(transcriber) =
    models.openai_transcriber(
      url:,
      key: "secret",
      model: "whisper-1",
      price_version: "test-1",
      minute_price:,
      timeout_ms: 5000,
    )
  transcriber
}

pub fn the_recording_goes_as_a_file_of_a_form_test() -> Nil {
  let seen = process.new_subject()
  let url = serve(seen, 200, "{\"text\":\"Hello\"}")
  let paid = meter(process.new_subject(), Ok(Nil), Ok(Nil))
  // Bytes that are no text.
  let recording = wav(<<255, 254, 0, 13, 10, 45>>)
  let assert Ok(models.Transcript("Hello", _)) = ask(paid, real(url), recording)
  let assert Ok(Seen(path, authorization, kind, body)) =
    process.receive(seen, within: 5000)
  assert path == "/v1/audio/transcriptions"
  assert authorization == "Bearer secret"
  let assert "multipart/form-data; boundary=" <> boundary = kind
  let expected =
    bit_array.concat([
      <<
        "--":utf8,
        boundary:utf8,
        "\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\nwhisper-1\r\n--":utf8,
        boundary:utf8,
        "\r\nContent-Disposition: form-data; name=\"file\"; filename=\"recording.wav\"\r\nContent-Type: audio/wav\r\n\r\n":utf8,
      >>,
      recording,
      <<"\r\n--":utf8, boundary:utf8, "--\r\n":utf8>>,
    ])
  assert body == expected
}

pub fn an_answer_without_text_is_none_test() -> Nil {
  let paid = meter(process.new_subject(), Ok(Nil), Ok(Nil))
  let answer = fn(status, body) {
    let url = serve(process.new_subject(), status, body)
    ask(paid, real(url), wav(second))
  }
  assert answer(500, "broken") == Error(models.NoTranscript("http_500"))
  assert answer(200, "{}") == Error(models.NoTranscript("invalid_reply"))
}

pub fn a_transcriber_needs_an_address_a_key_and_a_price_test() -> Nil {
  let build = fn(url, key, model, price) {
    case
      models.openai_transcriber(
        url:,
        key:,
        model:,
        price_version: "test-1",
        minute_price: price,
        timeout_ms: 1000,
      )
    {
      Ok(_) -> ""
      Error(invalid) -> invalid.field
    }
  }
  let url = "https://speech.example/v1"
  assert build(url, "secret", "whisper-1", 1) == ""
  assert build("speech", "secret", "whisper-1", 1) == "url"
  assert build(url, "two words", "whisper-1", 1) == "key"
  assert build(url, "secret", "a\r\nb", 1) == "name"
  assert build(url, "secret", "whisper-1", 0) == "input_price"
}
