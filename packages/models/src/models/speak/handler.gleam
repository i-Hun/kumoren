//// Slice: read one text aloud, paid like a model request: reserve, send once,
//// settle. The price is per character, so it is known before the text is sent.
//// The sound is not kept.

import gleam/bit_array
import gleam/bool
import gleam/crypto
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import models/domain
import models/ports

/// Characters of a text, the limit of the interface of OpenAI.
pub const text_limit = 4096

/// Bytes of the sound that is taken.
pub const sound_limit = 10_000_000

/// A server that reads text aloud, and its price.
pub type Speaker {
  Speaker(
    model: String,
    price_version: String,
    /// Microdollars per million characters.
    character_price: Int,
    /// Sends one text once and gives an MP3 file.
    send: fn(String) -> Result(BitArray, ports.Interrupted),
  )
}

pub type Command {
  Command(
    request_id: String,
    turn_id: String,
    account: String,
    period: String,
    text: String,
  )
}

/// The sound and what it cost. With `unsettled` the price is not recorded and
/// stays held.
pub type Spoken {
  Spoken(sound: BitArray, cost_micro: Int, unsettled: Option(ports.MeterError))
}

pub type Refusal {
  /// Empty or longer than `text_limit`.
  InvalidText
  /// Nothing was sent.
  Unpaid(ports.MeterError)
  /// It may have been paid; the price stays counted.
  NoSound(code: String)
}

pub fn handle(
  meter: ports.Meter,
  speaker: Speaker,
  command: Command,
) -> Result(Spoken, Refusal) {
  let Command(request_id:, turn_id:, account:, period:, text:) = command
  // The server counts code points.
  let characters = text |> string.to_utf_codepoints |> list.length
  use <- bool.guard(
    when: string.trim(text) == "" || characters > text_limit,
    return: Error(InvalidText),
  )
  // Rounded up, so never free.
  let cost = { characters * speaker.character_price + 999_999 } / 1_000_000
  use _ <- result.try(
    meter.reserve(ports.Reserve(
      request_id:,
      turn_id:,
      account:,
      period:,
      route: speaker.model,
      request_digest: "text/" <> digest(text),
      price_version: speaker.price_version,
      maximum_micro: cost,
      turn_limit_micro: cost,
      turn_request_limit: 1,
    ))
    |> result.try(fn(_) { meter.mark_sent(request_id, None) })
    |> result.map_error(Unpaid),
  )
  use sound <- result.try(
    speaker.send(text)
    |> result.map_error(fn(interrupted) {
      NoSound(domain.failure_code(interrupted.failure))
    }),
  )
  let size = bit_array.byte_size(sound)
  use <- bool.guard(
    when: size == 0 || size > sound_limit,
    return: Error(NoSound("invalid_reply")),
  )
  // The journal counts tokens, so the characters stand for the input tokens.
  let used =
    ports.Usage(
      model_actual: speaker.model,
      input_tokens: characters,
      output_tokens: 0,
      cache: domain.cache(characters, read_tokens: 0, write_tokens: 0),
      cost_micro: cost,
    )
  let unsettled = case meter.settle(request_id, used) {
    Ok(Nil) -> None
    Error(error) -> Some(error)
  }
  Ok(Spoken(sound:, cost_micro: cost, unsettled:))
}

fn digest(text: String) -> String {
  crypto.hash(crypto.Sha256, <<text:utf8>>) |> bit_array.base16_encode
}
