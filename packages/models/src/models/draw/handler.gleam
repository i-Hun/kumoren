//// Slice: make one image from a description, paid like a model request:
//// reserve, send once, settle. The price is per image, so it is known before
//// the request is sent. A repeat of a request that was sent is refused, never
//// sent again.

import gleam/bit_array
import gleam/bool
import gleam/crypto
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import models/domain
import models/ports

/// Characters of a description.
pub const prompt_limit = 4000

/// Bytes of an image that is taken.
pub const image_limit = 10_000_000

/// A server that makes images, and the price of one.
pub type Drawer {
  Drawer(
    model: String,
    price_version: String,
    /// Microdollars per image.
    image_price: Int,
    /// Sends one description once and gives the bytes of the image.
    send: fn(String) -> Result(BitArray, ports.Interrupted),
  )
}

pub type Command {
  Command(
    request_id: String,
    turn_id: String,
    account: String,
    period: String,
    prompt: String,
    /// The most that all requests of the turn may cost, and how many they are.
    turn_limit_micro: Int,
    turn_request_limit: Int,
  )
}

/// The image and the usual ending of its name. With `unsettled` the price is
/// not recorded and stays held.
pub type Drawn {
  Drawn(
    content: BitArray,
    extension: String,
    cost_micro: Int,
    unsettled: Option(ports.MeterError),
  )
}

pub type Refusal {
  /// Empty or longer than `prompt_limit`.
  InvalidPrompt
  /// Nothing was sent.
  Unpaid(ports.MeterError)
  /// It may have been paid; the price stays counted.
  NoImage(code: String)
}

pub fn handle(
  meter: ports.Meter,
  drawer: Drawer,
  command: Command,
) -> Result(Drawn, Refusal) {
  let Command(request_id:, prompt:, ..) = command
  use <- bool.guard(
    when: string.trim(prompt) == "" || string.length(prompt) > prompt_limit,
    return: Error(InvalidPrompt),
  )
  let cost = drawer.image_price
  use _ <- result.try(
    meter.reserve(ports.Reserve(
      request_id:,
      turn_id: command.turn_id,
      account: command.account,
      period: command.period,
      route: drawer.model,
      request_digest: "prompt/" <> digest(prompt),
      price_version: drawer.price_version,
      maximum_micro: cost,
      turn_limit_micro: command.turn_limit_micro,
      turn_request_limit: command.turn_request_limit,
    ))
    |> result.try(fn(_) { meter.mark_sent(request_id, None) })
    |> result.map_error(Unpaid),
  )
  use content <- result.try(
    drawer.send(prompt)
    |> result.map_error(fn(interrupted) {
      NoImage(domain.failure_code(interrupted.failure))
    }),
  )
  use extension <- result.try(extension(content))
  // The journal counts tokens, so one image stands for one input token.
  let used =
    ports.Usage(
      model_actual: drawer.model,
      input_tokens: 1,
      output_tokens: 0,
      cache: domain.cache(1, read_tokens: 0, write_tokens: 0),
      cost_micro: cost,
    )
  let unsettled = case meter.settle(request_id, used) {
    Ok(Nil) -> None
    Error(error) -> Some(error)
  }
  Ok(Drawn(content:, extension:, cost_micro: cost, unsettled:))
}

fn digest(prompt: String) -> String {
  crypto.hash(crypto.Sha256, <<prompt:utf8>>) |> bit_array.base16_encode
}

/// By the first bytes. An image that nobody can open is not settled: what it
/// cost is not known, so the price stays held.
fn extension(content: BitArray) -> Result(String, Refusal) {
  use <- bool.guard(
    when: bit_array.byte_size(content) > image_limit,
    return: Error(NoImage("image_too_large")),
  )
  case content {
    <<0x89, "PNG\r\n":utf8, 0x1A, "\n":utf8, _:bytes>> -> Ok("png")
    <<0xFF, 0xD8, 0xFF, _:bytes>> -> Ok("jpg")
    <<"RIFF":utf8, _:bytes-size(4), "WEBP":utf8, _:bytes>> -> Ok("webp")
    _ -> Error(NoImage("not_an_image"))
  }
}
