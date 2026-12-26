//// Adapter of the speaker: one text to the speech address of an
//// OpenAI-compatible server, such as `https://host/v1`. It asks for MP3,
//// which browsers and chats play.

import gleam/bit_array
import gleam/http/request.{type Request}
import gleam/json
import gleam/result
import models/domain
import models/outbound
import models/ports

/// The `send` of a speaker. Nothing is sent here, so a wrong key shows only
/// later.
pub fn sender(
  url url: String,
  key key: String,
  model model: String,
  voice voice: String,
  timeout_ms timeout_ms: Int,
) -> Result(fn(String) -> Result(BitArray, ports.Interrupted), outbound.Invalid) {
  use request <- result.map(outbound.request(
    url:,
    key:,
    timeout_ms:,
    path: "/audio/speech",
  ))
  fn(text) {
    send(request, model, voice, text, timeout_ms)
    |> result.map_error(ports.Interrupted)
  }
}

fn send(
  request: Request(String),
  model: String,
  voice: String,
  text: String,
  timeout_ms: Int,
) -> Result(BitArray, domain.Failure) {
  let body =
    json.object([
      #("model", json.string(model)),
      #("voice", json.string(voice)),
      #("input", json.string(text)),
      #("response_format", json.string("mp3")),
    ])
    |> json.to_string
  use #(status, _, sound) <- result.try(outbound.send(
    request,
    content_type: "application/json",
    body: bit_array.from_string(body),
    timeout_ms:,
  ))
  case status {
    200 -> Ok(sound)
    _ -> Error(domain.Refused(status:, wait: domain.NotAsked))
  }
}
