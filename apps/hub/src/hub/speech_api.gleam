//// A text read aloud in the public API, for a person who wants to hear an
//// answer. Neither the text nor the sound is kept (ADR-0110).

import gleam/bit_array
import gleam/bytes_tree
import gleam/crypto
import gleam/dynamic/decode
import gleam/http/response
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/person_meter
import hub/reply
import model_media
import people.{type Person}
import wisp.{type Request, type Response}

/// The reply is an MP3 file. Every request is paid anew.
pub fn speak(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  case context.media.speaker {
    None -> reply.problem("no_speech", 409)
    Some(speaker) -> {
      use body <- wisp.require_json(request)
      let decoder = {
        use text <- decode.field("text", decode.string)
        decode.success(text)
      }
      case decode.run(body, decoder) {
        Error(_) -> reply.problem("invalid_body", 422)
        Ok(text) -> {
          let id =
            "speech-"
            <> string.lowercase(
              bit_array.base16_encode(crypto.strong_random_bytes(16)),
            )
          case say(context, speaker, person.id, id:, text:) {
            Ok(sound) ->
              wisp.ok()
              |> response.set_header("content-type", "audio/mpeg")
              |> response.set_header("x-content-type-options", "nosniff")
              |> response.set_body(wisp.Bytes(bytes_tree.from_bit_array(sound)))
            Error(refusal) -> refused(refusal)
          }
        }
      }
    }
  }
}

/// The sound of a text for this person, paid for them. `id` is paid once.
pub fn say(
  context: Context,
  speaker: model_media.Speaker,
  person: String,
  id id: String,
  text text: String,
) -> Result(BitArray, model_media.Refusal) {
  use model_media.Speech(sound:, unsettled:) <- result.map(model_media.speak(
    person_meter.new(context, person, id, "speech.request"),
    speaker,
    request_id: id,
    turn_id: id,
    account: context.account,
    period: context.period,
    text:,
  ))
  case unsettled {
    None -> Nil
    Some(reason) -> wisp.log_error("speech not settled: " <> reason)
  }
  sound
}

fn refused(refusal: model_media.Refusal) -> Response {
  case refusal {
    model_media.InvalidRequest -> reply.problem("invalid_text", 422)
    model_media.LimitReached -> reply.problem("limit_reached", 409)
    model_media.TryAgain -> reply.problem("try_again", 503)
    model_media.NoAnswer(code:) -> {
      wisp.log_warning("no speech: " <> code)
      reply.problem("speech_failed", 502)
    }
    model_media.AlreadyRequested | model_media.NotPaid(..) ->
      reply.defect("speech: " <> string.inspect(refusal))
  }
}
