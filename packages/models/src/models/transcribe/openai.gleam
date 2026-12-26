//// Adapter of the transcriber: one recording to the transcription address of
//// an OpenAI-compatible server, such as `https://host/v1`.

import gleam/bit_array
import gleam/crypto
import gleam/dynamic/decode
import gleam/http/request.{type Request}
import gleam/json
import gleam/result
import gleam/string
import models/domain
import models/outbound
import models/ports
import models/transcribe/ogg

/// A longer answer is no text of five minutes.
const answer_limit = 1_000_000

/// The `send` of a transcriber. Nothing is sent here, so a wrong key shows only
/// later.
pub fn sender(
  url url: String,
  key key: String,
  model model: String,
  timeout_ms timeout_ms: Int,
) -> Result(fn(BitArray) -> Result(String, ports.Interrupted), outbound.Invalid) {
  use request <- result.map(outbound.request(
    url:,
    key:,
    timeout_ms:,
    path: "/audio/transcriptions",
  ))
  fn(recording) {
    send(request, model, recording, timeout_ms)
    |> result.map_error(ports.Interrupted)
  }
}

fn send(
  request: Request(String),
  model: String,
  recording: BitArray,
  timeout_ms: Int,
) -> Result(String, domain.Failure) {
  // Random, so that no sound can end its own part and add a field.
  let boundary =
    crypto.strong_random_bytes(16)
    |> bit_array.base16_encode
    |> string.lowercase
  use #(status, _, body) <- result.try(outbound.send(
    request,
    content_type: "multipart/form-data; boundary=" <> boundary,
    body: form(boundary, model, recording),
    timeout_ms:,
  ))
  case status {
    200 -> text(body)
    _ -> Error(domain.Refused(status:, wait: domain.NotAsked))
  }
}

fn form(boundary: String, model: String, recording: BitArray) -> BitArray {
  let #(name, kind) = case ogg.is_ogg(recording) {
    True -> #("recording.ogg", "audio/ogg")
    False -> #("recording.wav", "audio/wav")
  }
  let part = fn(headers: String) {
    "--"
    <> boundary
    <> "\r\nContent-Disposition: form-data; "
    <> headers
    <> "\r\n\r\n"
  }
  bit_array.concat([
    <<part("name=\"model\""):utf8, model:utf8, "\r\n":utf8>>,
    <<
      part(
        "name=\"file\"; filename=\"" <> name <> "\"\r\nContent-Type: " <> kind,
      ):utf8,
    >>,
    recording,
    <<"\r\n--":utf8, boundary:utf8, "--\r\n":utf8>>,
  ])
}

fn text(body: BitArray) -> Result(String, domain.Failure) {
  case bit_array.byte_size(body) > answer_limit {
    True -> Error(domain.Lost("reply_too_large"))
    False ->
      json.parse_bits(body, decode.at(["text"], decode.string))
      |> result.replace_error(domain.Lost("invalid_reply"))
  }
}
