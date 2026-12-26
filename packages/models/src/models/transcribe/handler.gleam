//// Slice: write down one recording of a person, paid like a model request:
//// reserve, send once, settle. The price is per minute and the recording says
//// how long it is, so the price is known before it is sent. Neither the
//// recording nor its text is kept (ADR-0090).

import gleam/bit_array
import gleam/bool
import gleam/int
import gleam/option.{type Option, None, Some}
import gleam/result
import models/domain
import models/ports
import models/transcribe/ogg

/// Bytes in a second of the WAV format that is taken, 16 000 samples a
/// second, mono, 16 bits. Ogg with Opus is priced by the same measure.
const bytes_a_second = 32_000

/// The header of such a file.
const header_bytes = 44

/// Five minutes.
pub const byte_limit = 9_600_044

/// A server that writes down recordings, and the price of it.
pub type Transcriber {
  Transcriber(
    model: String,
    price_version: String,
    /// Microdollars per minute.
    minute_price: Int,
    /// Sends one recording once and gives its text.
    send: fn(BitArray) -> Result(String, ports.Interrupted),
  )
}

/// The model, the version and the price are held to the rules of a route.
pub fn priced(
  model: String,
  price_version: String,
  minute_price: Int,
  send: fn(BitArray) -> Result(String, ports.Interrupted),
) -> Result(Transcriber, domain.Invalid) {
  domain.route(
    name: model,
    price_version:,
    input_price: minute_price,
    output_price: minute_price,
    max_output_tokens: 1,
  )
  |> result.map(fn(_) {
    Transcriber(model:, price_version:, minute_price:, send:)
  })
}

/// Every command is a new request with its own money: there is no replay,
/// because no text is kept.
pub type Command {
  Command(
    request_id: String,
    turn_id: String,
    account: String,
    period: String,
    recording: BitArray,
  )
}

/// The text, and what it cost. With `unsettled` the price is not recorded and
/// stays held.
pub type Heard {
  Heard(text: String, cost_micro: Int, unsettled: Option(ports.MeterError))
}

pub type Refusal {
  /// Neither a WAV file of this one format nor Ogg with Opus, or one without
  /// sound.
  NotARecording
  TooLong
  /// Nothing was sent.
  Unpaid(ports.MeterError)
  /// It may have been paid; the price stays counted.
  NoText(code: String)
}

pub fn handle(
  meter: ports.Meter,
  transcriber: Transcriber,
  command: Command,
) -> Result(Heard, Refusal) {
  let Command(request_id:, turn_id:, account:, period:, recording:) = command
  use <- bool.guard(
    when: bit_array.byte_size(recording) > byte_limit,
    return: Error(TooLong),
  )
  use sound <- result.try(case ogg.is_ogg(recording) {
    False -> sound_bytes(recording)
    True -> opus_bytes(recording)
  })
  let cost = price(sound, transcriber.minute_price)
  use _ <- result.try(
    meter.reserve(ports.Reserve(
      request_id:,
      turn_id:,
      account:,
      period:,
      route: transcriber.model,
      request_digest: "sound/" <> int.to_string(sound),
      price_version: transcriber.price_version,
      maximum_micro: cost,
      turn_limit_micro: cost,
      turn_request_limit: 1,
    ))
    |> result.try(fn(_) { meter.mark_sent(request_id, None) })
    |> result.map_error(Unpaid),
  )
  use text <- result.try(
    transcriber.send(recording)
    |> result.map_error(fn(interrupted) {
      NoText(domain.failure_code(interrupted.failure))
    }),
  )
  // The journal has no column for seconds, so they stand for the input tokens.
  let seconds = round_up(sound, bytes_a_second)
  let used =
    ports.Usage(
      model_actual: transcriber.model,
      input_tokens: seconds,
      output_tokens: 0,
      cache: domain.cache(seconds, read_tokens: 0, write_tokens: 0),
      cost_micro: cost,
    )
  let unsettled = case meter.settle(request_id, used) {
    Ok(Nil) -> None
    Error(error) -> Some(error)
  }
  Ok(Heard(text:, cost_micro: cost, unsettled:))
}

/// What a voice message of a chat is: its length as that of a WAV file.
fn opus_bytes(recording: BitArray) -> Result(Int, Refusal) {
  use samples <- result.try(
    ogg.samples(recording) |> result.replace_error(NotARecording),
  )
  let sound = ogg.as_sound_bytes(samples, bytes_a_second)
  use <- bool.guard(sound > byte_limit - header_bytes, Error(TooLong))
  Ok(sound)
}

/// The bytes of sound behind the header. The header has to be the plain one of
/// 44 bytes and its last length the rest of the file, so that the server cannot
/// hear more than is paid.
fn sound_bytes(recording: BitArray) -> Result(Int, Refusal) {
  case recording {
    <<
      "RIFF",
      _:size(32),
      "WAVEfmt ",
      16:little-size(32),
      // PCM, one channel.
      1:little-size(16),
      1:little-size(16),
      16_000:little-size(32),
      32_000:little-size(32),
      2:little-size(16),
      16:little-size(16),
      "data",
      stated:little-size(32),
      _:bytes,
    >> -> {
      let sound = bit_array.byte_size(recording) - header_bytes
      case stated == sound && sound > 0 {
        True -> Ok(sound)
        False -> Error(NotARecording)
      }
    }
    _ -> Error(NotARecording)
  }
}

/// Rounded up, so never free.
fn price(sound: Int, minute_price: Int) -> Int {
  round_up(sound * minute_price, bytes_a_second * 60)
}

fn round_up(number: Int, divisor: Int) -> Int {
  { number + divisor - 1 } / divisor
}
