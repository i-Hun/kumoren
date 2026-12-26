//// The request ids of one series of sends, and whether a send may go out now.
//// Pure: it only asks the ports.

import gleam/bit_array
import gleam/int
import gleam/option.{type Option, None, Some}
import gleam/result
import models/complete/retry
import models/domain
import models/ports

/// One additional route, selected by the hub, never by the caller's input.
pub type Spare {
  Spare(
    route: domain.Route,
    provider: ports.Provider,
    policy: retry.Policy,
    input_tokens: Int,
    turn_limit_micro: Int,
    turn_request_limit: Int,
    reserved: Bool,
  )
}

/// The input and the limits authorized by the hub, not the provider.
pub type Command {
  Command(
    request_id: String,
    turn_id: String,
    account: String,
    period: String,
    route: String,
    spare: Option(Spare),
    input: String,
    image: fn(String) -> Result(ports.Image, ports.ImageError),
    turn_limit_micro: Int,
    turn_request_limit: Int,
    show: Option(fn(String, String) -> Result(Nil, ports.NotShown)),
  )
}

pub fn switch(command: Command, spare: Spare) -> Command {
  Command(
    ..command,
    request_id: spare_id(command.request_id),
    route: domain.name(spare.route),
    spare: None,
    turn_limit_micro: int.min(command.turn_limit_micro, spare.turn_limit_micro),
    turn_request_limit: int.min(
      command.turn_request_limit,
      spare.turn_request_limit,
    ),
  )
}

pub fn reserve(
  meter: ports.Meter,
  command: Command,
  id: String,
  route: domain.Route,
  digest: String,
  maximum: Int,
) -> Result(Nil, ports.MeterError) {
  meter.reserve(ports.Reserve(
    request_id: id,
    turn_id: command.turn_id,
    account: command.account,
    period: command.period,
    route: domain.name(route),
    request_digest: digest,
    price_version: domain.price_version(route),
    maximum_micro: maximum,
    turn_limit_micro: command.turn_limit_micro,
    turn_request_limit: command.turn_request_limit,
  ))
}

pub fn spare_id(id: String) -> String {
  id <> "/spare"
}

pub fn fits(spare: Spare, input: String, images: Int) -> Bool {
  let tokens = domain.image_tokens(spare.route)
  { images == 0 || tokens > 0 }
  && domain.maximum_input(spare.route, input, images) <= spare.input_tokens
}

pub fn save(
  answers: ports.Answers,
  request_id: String,
  answer: domain.Answer,
  digest: String,
  input: String,
  route: domain.Route,
) -> Result(Nil, ports.AnswerError) {
  answers.save(
    request_id,
    ports.SavedAnswer(
      input_digest: digest,
      model: answer.model,
      output: answer.output,
      input_tokens: answer.input_tokens,
      output_tokens: answer.output_tokens,
      cache: answer.cache,
      input_bytes: bit_array.byte_size(bit_array.from_string(input)),
      route: domain.name(route),
    ),
  )
}

/// What to do with a reserved request.
pub type Permission {
  Send
  /// Sent too long ago to be in flight still, and without a saved answer.
  Abandoned
  /// Its money returned before it was sent, so nothing went out under the id.
  Released
}

pub fn check_time(
  in_time: Option(fn() -> Bool),
) -> Result(Nil, ports.MeterError) {
  case in_time {
    None -> Ok(Nil)
    Some(fits) ->
      case fits() {
        True -> Ok(Nil)
        False -> Error(ports.AdmissionDenied("model_window_expired"))
      }
  }
}

/// Only an unsettled send can be abandoned. A young send may still answer.
pub fn permit(
  meter: ports.Meter,
  policy: retry.Policy,
  request_id: String,
  in_time: Option(fn() -> Bool),
) -> Result(Permission, ports.MeterError) {
  case meter.mark_sent(request_id, in_time) {
    Ok(Nil) -> Ok(Send)
    Error(error) ->
      case error {
        ports.AlreadyReleased -> Ok(Released)
        ports.AlreadyRequested -> {
          use age_ms <- result.try(meter.sent_age_ms(request_id))
          case age_ms > retry.abandoned_after_ms(policy) {
            True -> Ok(Abandoned)
            False -> Error(error)
          }
        }
        ports.AdmissionDenied(..)
        | ports.BudgetExhausted
        | ports.PersonLimitReached
        | ports.TeamLimitReached
        | ports.KeyLimitReached
        | ports.TurnLimitReached
        | ports.TurnRequestsExhausted
        | ports.RequestIdReused
        | ports.AlreadySettled
        | ports.MeterUnavailable
        | ports.MeterRefused(..) -> Error(error)
      }
  }
}

/// The first attempt keeps the request id of the caller, every next one adds
/// its number. The engine key has no `/`, so a repeat of the caller starts at
/// attempt 1 and passes on only over abandoned and released ids.
pub fn attempt_id(request_id: String, number: Int) -> String {
  case number {
    1 -> request_id
    _ -> request_id <> "/" <> int.to_string(number)
  }
}
