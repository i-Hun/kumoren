//// The body of a new trigger.

import gleam/bool
import gleam/dynamic/decode.{type Decoder}
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/time/timestamp
import triggers

pub type Body {
  Body(
    name: String,
    prompt: String,
    team: Option(String),
    conversation: Option(String),
    script: Option(String),
    at: Option(String),
    cron: Option(String),
    zone: Option(String),
    event: Option(Event),
    /// `kept`, `chat` or `chat_if_news`.
    report: String,
  )
}

pub fn decoder() -> Decoder(Body) {
  let optional = fn(name, next) {
    decode.optional_field(name, None, decode.optional(decode.string), next)
  }
  use name <- decode.field("name", decode.string)
  use prompt <- decode.field("prompt", decode.string)
  use team <- optional("team")
  use conversation <- optional("conversation")
  use script <- optional("script")
  use at <- optional("at")
  use cron <- optional("cron")
  use zone <- optional("zone")
  use event <- decode.optional_field(
    "event",
    None,
    decode.optional(event_decoder()),
  )
  use report <- decode.optional_field("report", "kept", decode.string)
  decode.success(Body(
    name:,
    prompt:,
    team:,
    conversation:,
    script:,
    at:,
    cron:,
    zone:,
    event:,
    report:,
  ))
}

/// The code of why the body names no time.
pub type NoPlan {
  NoPlan(code: String)
}

fn event_decoder() -> Decoder(Event) {
  use check <- decode.field("check", decode.string)
  use header <- decode.optional_field("header", "", decode.string)
  use only <- decode.optional_field(
    "only",
    None,
    decode.optional(only_decoder()),
  )
  decode.success(Event(check:, header: string.lowercase(header), only:))
}

fn only_decoder() -> Decoder(triggers.Only) {
  use field <- decode.field("field", decode.string)
  use values <- decode.field("values", decode.list(decode.string))
  decode.success(triggers.only(field, values))
}

/// What the body says about the events of another program.
pub type Event {
  Event(check: String, header: String, only: Option(triggers.Only))
}

/// One time, an expression with its zone, or events.
pub fn plan(
  at: Option(String),
  cron: Option(String),
  zone: Option(String),
  event: Option(Event),
) -> Result(triggers.Plan, NoPlan) {
  case event {
    Some(event) -> event_plan(event, at, cron, zone)
    None -> time_plan(at, cron, zone)
  }
}

/// Events come without a time.
fn event_plan(
  event: Event,
  at: Option(String),
  cron: Option(String),
  zone: Option(String),
) -> Result(triggers.Plan, NoPlan) {
  use <- bool.guard(
    option.is_some(at) || option.is_some(cron) || option.is_some(zone),
    Error(NoPlan("invalid_event")),
  )
  use check <- result.map(case event.check, event.header {
    "standard", "" -> Ok(triggers.standard)
    "signed", header -> Ok(triggers.signed(header))
    "token", header -> Ok(triggers.token(header))
    _, _ -> Error(NoPlan("invalid_event"))
  })
  triggers.event(check, event.only)
}

fn time_plan(
  at: Option(String),
  cron: Option(String),
  zone: Option(String),
) -> Result(triggers.Plan, NoPlan) {
  case at, cron, zone {
    Some(at), None, None ->
      timestamp.parse_rfc3339(at)
      |> result.map(fn(at) {
        let #(seconds, _) = timestamp.to_unix_seconds_and_nanoseconds(at)
        triggers.once(seconds)
      })
      |> result.replace_error(NoPlan("invalid_time"))
    None, Some(expression), Some(zone) -> Ok(triggers.cron(expression, zone))
    None, Some(_), None -> Error(NoPlan("unknown_zone"))
    _, _, _ -> Error(NoPlan("invalid_time"))
  }
}
