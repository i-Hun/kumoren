//// The third public file of the models module, because `models` is full: paid
//// requests whose answer is not text (ADR-0108). Each is paid like a model
//// request: reserve, send once, settle.

import gleam/option
import gleam/result
import gleam/string
import models
import models/domain
import models/draw/handler as draw_handler
import models/draw/openai as draw_openai
import models/outbound
import models/ports
import models/speak/handler as speak_handler
import models/speak/openai as speak_openai

/// Why nothing came back.
pub type Refusal {
  /// The request cannot be sent: empty or too long. Nothing was paid.
  InvalidRequest
  /// Nothing was sent: no money or no requests left.
  LimitReached
  /// This request was sent before and is not sent again.
  AlreadyRequested
  /// Nothing was sent, and it may work later.
  TryAgain
  /// Nothing was sent: the turn may not spend, or a defect.
  NotPaid(detail: String)
  /// It may have been paid; the price stays counted.
  NoAnswer(code: String)
}

/// A server that makes images, and its price per image. Built by
/// `openai_drawer` or `drawer`.
pub type Drawer =
  draw_handler.Drawer

pub type Drawing {
  Drawing(
    content: BitArray,
    /// `png`, `jpg` or `webp`.
    extension: String,
    /// Set when the price is not recorded and stays held.
    unsettled: option.Option(String),
  )
}

/// Makes one image: reserve, send once, settle. The same `request_id` is never
/// sent twice.
pub fn draw(
  meter: models.Meter,
  drawer: Drawer,
  request_id request_id: String,
  turn_id turn_id: String,
  account account: String,
  period period: String,
  prompt prompt: String,
  turn_limit_micro turn_limit_micro: Int,
  turn_request_limit turn_request_limit: Int,
) -> Result(Drawing, Refusal) {
  let command =
    draw_handler.Command(
      request_id:,
      turn_id:,
      account:,
      period:,
      prompt:,
      turn_limit_micro:,
      turn_request_limit:,
    )
  case draw_handler.handle(meter, drawer, command) {
    Ok(draw_handler.Drawn(content:, extension:, unsettled:, ..)) ->
      Ok(Drawing(
        content:,
        extension:,
        unsettled: option.map(unsettled, string.inspect),
      ))
    Error(draw_handler.InvalidPrompt) -> Error(InvalidRequest)
    Error(draw_handler.Unpaid(error)) -> Error(unpaid(error))
    Error(draw_handler.NoImage(code:)) -> Error(NoAnswer(code))
  }
}

/// A server that reads text aloud, and its price per character. Built by
/// `openai_speaker` or `speaker`.
pub type Speaker =
  speak_handler.Speaker

/// The most characters that are read aloud at once.
pub const text_limit = speak_handler.text_limit

pub type Speech {
  Speech(
    /// An MP3 file.
    sound: BitArray,
    /// Set when the price is not recorded and stays held.
    unsettled: option.Option(String),
  )
}

/// Reads one text aloud: reserve, send once, settle. The same `request_id` is
/// never sent twice.
pub fn speak(
  meter: models.Meter,
  speaker: Speaker,
  request_id request_id: String,
  turn_id turn_id: String,
  account account: String,
  period period: String,
  text text: String,
) -> Result(Speech, Refusal) {
  let command =
    speak_handler.Command(request_id:, turn_id:, account:, period:, text:)
  case speak_handler.handle(meter, speaker, command) {
    Ok(speak_handler.Spoken(sound:, unsettled:, ..)) ->
      Ok(Speech(sound:, unsettled: option.map(unsettled, string.inspect)))
    Error(speak_handler.InvalidText) -> Error(InvalidRequest)
    Error(speak_handler.Unpaid(error)) -> Error(unpaid(error))
    Error(speak_handler.NoSound(code:)) -> Error(NoAnswer(code))
  }
}

/// A speaker behind an OpenAI-compatible URL: `url` goes up to the version,
/// `character_price` is in microdollars per million characters.
pub fn openai_speaker(
  url url: String,
  key key: String,
  model model: String,
  voice voice: String,
  price_version price_version: String,
  character_price character_price: Int,
  timeout_ms timeout_ms: Int,
) -> Result(Speaker, models.Invalid) {
  use send <- result.try(
    speak_openai.sender(url:, key:, model:, voice:, timeout_ms:)
    |> result.map_error(invalid),
  )
  use Nil <- result.map(priced(model, price_version, character_price))
  speak_handler.Speaker(model:, price_version:, character_price:, send:)
}

/// A speaker with a `send` of its own, for tests.
pub fn speaker(
  model model: String,
  price_version price_version: String,
  character_price character_price: Int,
  send send: fn(String) -> Result(BitArray, models.Interrupted),
) -> Result(Speaker, models.Invalid) {
  use Nil <- result.map(priced(model, price_version, character_price))
  let send = fn(text) {
    send(text)
    |> result.map_error(fn(interrupted: models.Interrupted) {
      ports.Interrupted(failure: models.failure_to_domain(interrupted.failure))
    })
  }
  speak_handler.Speaker(model:, price_version:, character_price:, send:)
}

/// A drawer behind an OpenAI-compatible URL: `url` goes up to the version,
/// `image_price` is in microdollars.
pub fn openai_drawer(
  url url: String,
  key key: String,
  model model: String,
  price_version price_version: String,
  image_price image_price: Int,
  timeout_ms timeout_ms: Int,
) -> Result(Drawer, models.Invalid) {
  use send <- result.try(
    draw_openai.sender(url:, key:, model:, timeout_ms:)
    |> result.map_error(invalid),
  )
  use Nil <- result.map(priced(model, price_version, image_price))
  draw_handler.Drawer(model:, price_version:, image_price:, send:)
}

/// A drawer with a `send` of its own, for tests.
pub fn drawer(
  model model: String,
  price_version price_version: String,
  image_price image_price: Int,
  send send: fn(String) -> Result(BitArray, models.Interrupted),
) -> Result(Drawer, models.Invalid) {
  use Nil <- result.map(priced(model, price_version, image_price))
  let send = fn(prompt) {
    send(prompt)
    |> result.map_error(fn(interrupted: models.Interrupted) {
      ports.Interrupted(failure: models.failure_to_domain(interrupted.failure))
    })
  }
  draw_handler.Drawer(model:, price_version:, image_price:, send:)
}

/// The model, the version and the price are held to the rules of a route.
fn priced(
  model: String,
  price_version: String,
  price: Int,
) -> Result(Nil, models.Invalid) {
  domain.route(
    name: model,
    price_version:,
    input_price: price,
    output_price: price,
    max_output_tokens: 1,
  )
  |> result.replace(Nil)
  |> result.map_error(fn(invalid) { models.Invalid(invalid.field) })
}

fn invalid(problem: outbound.Invalid) -> models.Invalid {
  models.Invalid(outbound.field(problem))
}

fn unpaid(error: ports.MeterError) -> Refusal {
  case error {
    ports.BudgetExhausted
    | ports.PersonLimitReached
    | ports.TeamLimitReached
    | ports.KeyLimitReached
    | ports.TurnLimitReached
    | ports.TurnRequestsExhausted -> LimitReached
    ports.AlreadyRequested | ports.AlreadySettled -> AlreadyRequested
    ports.MeterUnavailable -> TryAgain
    ports.AdmissionDenied(code:) -> NotPaid(code)
    ports.MeterRefused(detail:) -> NotPaid(detail)
    ports.RequestIdReused -> NotPaid("request_id_reused")
    ports.AlreadyReleased -> NotPaid("already_released")
  }
}
