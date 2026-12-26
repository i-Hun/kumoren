//// Adapter of the drawer: one description to the image address of an
//// OpenAI-compatible server, such as `https://host/v1`. The server answers
//// with the image itself (`b64_json`); an address of an image is not fetched.

import gleam/bit_array
import gleam/dynamic/decode
import gleam/http/request.{type Request}
import gleam/json
import gleam/result
import models/domain
import models/outbound
import models/ports

/// The largest image in base64 and what stands around it.
const answer_limit = 14_000_000

/// The `send` of a drawer. Nothing is sent here, so a wrong key shows only
/// later.
pub fn sender(
  url url: String,
  key key: String,
  model model: String,
  timeout_ms timeout_ms: Int,
) -> Result(fn(String) -> Result(BitArray, ports.Interrupted), outbound.Invalid) {
  use request <- result.map(outbound.request(
    url:,
    key:,
    timeout_ms:,
    path: "/images/generations",
  ))
  fn(prompt) {
    send(request, model, prompt, timeout_ms)
    |> result.map_error(ports.Interrupted)
  }
}

fn send(
  request: Request(String),
  model: String,
  prompt: String,
  timeout_ms: Int,
) -> Result(BitArray, domain.Failure) {
  let body =
    json.object([
      #("model", json.string(model)),
      #("prompt", json.string(prompt)),
      #("n", json.int(1)),
    ])
    |> json.to_string
  use #(status, _, answer) <- result.try(outbound.send(
    request,
    content_type: "application/json",
    body: bit_array.from_string(body),
    timeout_ms:,
  ))
  case status {
    200 -> image(answer)
    _ -> Error(domain.Refused(status:, wait: domain.NotAsked))
  }
}

fn image(answer: BitArray) -> Result(BitArray, domain.Failure) {
  case bit_array.byte_size(answer) > answer_limit {
    True -> Error(domain.Lost("reply_too_large"))
    False -> {
      let first = {
        use images <- decode.field(
          "data",
          decode.list(decode.at(["b64_json"], decode.string)),
        )
        decode.success(images)
      }
      case json.parse_bits(answer, first) {
        Ok([text, ..]) ->
          bit_array.base64_decode(text)
          |> result.replace_error(domain.Lost("invalid_reply"))
        Ok([]) | Error(_) -> Error(domain.Lost("invalid_reply"))
      }
    }
  }
}
