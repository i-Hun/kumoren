//// Dictation in the public API: a recording of a person becomes text, which
//// they send themselves. The recording and the text are not kept (ADR-0090).

import gleam/bit_array
import gleam/crypto
import gleam/json
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/person_meter
import hub/reply
import models
import people.{type Person}
import wisp.{type Request, type Response}

/// The body is a WAV file. Every request is paid anew.
pub fn transcribe(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  use transcriber <- configured(context.media.transcriber)
  let request = wisp.set_max_body_size(request, models.recording_byte_limit)
  use recording <- wisp.require_bit_array_body(request)
  case write_down(context, transcriber, person.id, recording) {
    Ok(text) -> reply.ok([#("text", json.string(text))], 200)
    Error(reason) -> refused(reason)
  }
}

/// The text of a recording of this person, paid for them.
pub fn write_down(
  context: Context,
  transcriber: models.Transcriber,
  person: String,
  recording: BitArray,
) -> Result(String, models.NotTranscribed) {
  // A turn of its own for the money: the journal counts by turns.
  let id =
    "dictation-"
    <> string.lowercase(bit_array.base16_encode(crypto.strong_random_bytes(16)))
  use models.Transcript(text:, billing:) <- result.map(models.transcribe(
    person_meter.new(context, person, id, "dictation.request"),
    transcriber,
    request_id: id,
    turn_id: id,
    account: context.account,
    period: context.period,
    recording:,
  ))
  case billing {
    models.Charged(_) -> Nil
    models.Held(reason:, ..) ->
      wisp.log_error("dictation not settled: " <> string.inspect(reason))
  }
  text
}

fn configured(
  transcriber: Option(models.Transcriber),
  next: fn(models.Transcriber) -> Response,
) -> Response {
  case transcriber {
    Some(transcriber) -> next(transcriber)
    None -> reply.problem("no_dictation", 409)
  }
}

fn refused(reason: models.NotTranscribed) -> Response {
  case reason {
    models.NotARecording -> reply.problem("invalid_recording", 422)
    models.RecordingTooLong -> wisp.content_too_large()
    models.NoTranscript(code:) -> {
      wisp.log_warning("no transcript: " <> code)
      reply.problem("transcription_failed", 502)
    }
    models.NotPaid(refusal) ->
      case refusal {
        models.BudgetExhausted
        | models.PersonLimitReached
        | models.TeamLimitReached
        | models.KeyLimitReached -> reply.problem("limit_reached", 409)
        models.MeterUnavailable -> reply.problem("try_again", 503)
        models.AdmissionDenied(_)
        | models.RouteNotAllowed
        | models.InvalidInput
        | models.ImagesNotAllowed
        | models.UnknownImage
        | models.ImagesUnavailable(_)
        | models.TurnLimitReached
        | models.TurnRequestsExhausted
        | models.RequestIdReused
        | models.AlreadyRequested
        | models.AlreadyReleased
        | models.MeterRefused(_)
        | models.AnswersUnavailable(_)
        | models.OutcomeUnknown(..) ->
          reply.defect("dictation: " <> string.inspect(refusal))
      }
  }
}
