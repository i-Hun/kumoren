//// A voice message of a chat becomes a message of its person, and its answer
//// comes back as sound too (ADR-0110). A voice message is a post without text
//// with one Ogg file; its sound and its text are not kept beside the message.

import gleam/bool
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context, type Mattermost}
import hub/dictation_api
import hub/mattermost/log
import hub/speech_api
import mattermost.{type File, type Message, type Post}
import model_media
import models

/// Stands under the words of a voice message. The model reads it, and the
/// answer to such a message is spoken too.
const note = "[voice message, written down by the server]"

/// How long a post waits for a file that the chat does not give.
const patience_ms = 300_000

pub type Heard {
  /// The message that the post becomes.
  Words(text: String)
  /// The post cannot be a message, and why in words for the person.
  Refused(reason: String)
  /// The post is what it was before: a message with its files.
  NotVoice
}

/// An error leaves the post for a later pass. Every pass that gets to the
/// server pays it again.
pub fn hear(
  context: Context,
  bot: Mattermost,
  post: Post,
  person: String,
) -> Result(Heard, log.Postponed) {
  case context.media.transcriber, post.files, string.trim(post.message) {
    Some(transcriber), [file], "" -> {
      use <- bool.guard(!is_voice(file), Ok(NotVoice))
      case bot.api.file(file.id) {
        Ok(Some(content)) ->
          words(dictation_api.write_down(context, transcriber, person, content))
        Ok(None) -> Ok(NotVoice)
        Error(failure) -> {
          let waited_ms = context.clock.now() * 1000 - post.create_at
          case waited_ms > patience_ms {
            True -> Ok(Refused("your voice message cannot be read."))
            False ->
              Error(failure)
              |> result.map_error(mattermost.api_failure_to_string)
              |> log.failed("a voice message")
          }
        }
      }
    }
    _, _, _ -> Ok(NotVoice)
  }
}

/// Chats name their voice messages so; a larger file is no recording of five
/// minutes.
fn is_voice(file: File) -> Bool {
  file.bytes <= models.recording_byte_limit
  && string.ends_with(string.lowercase(file.name), ".ogg")
}

fn words(
  heard: Result(String, models.NotTranscribed),
) -> Result(Heard, log.Postponed) {
  let unwritten =
    Refused(
      "your voice message was not written down: send it again or type it.",
    )
  case heard {
    Ok(text) ->
      Ok(case string.trim(text) {
        "" -> Refused("no words were heard in your voice message.")
        text -> Words(text <> "\n\n" <> note)
      })
    // An Ogg file with something else than Opus in it.
    Error(models.NotARecording) -> Ok(NotVoice)
    Error(models.RecordingTooLong) ->
      Ok(Refused("your voice message is longer than five minutes."))
    Error(models.NotPaid(refusal)) ->
      case refusal {
        models.BudgetExhausted
        | models.PersonLimitReached
        | models.TeamLimitReached
        | models.KeyLimitReached ->
          Ok(Refused(
            "your voice message was not written down: a spend limit is reached.",
          ))
        models.MeterUnavailable -> Error(log.Waiting)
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
        | models.OutcomeUnknown(..) -> {
          let _ = log.failed(Error(string.inspect(refusal)), "a voice message")
          Ok(unwritten)
        }
      }
    Error(models.NoTranscript(code:)) -> {
      let _ = log.failed(Error(code), "a voice message")
      Ok(unwritten)
    }
  }
}

pub fn was_spoken(text: String) -> Bool {
  string.ends_with(text, note)
}

/// Posts the answer of the turn as sound, after its text. It is paid once for
/// a turn and is one attempt. `allowed` is asked before each post.
pub fn answer(
  context: Context,
  bot: Mattermost,
  message: Message,
  turn_id: String,
  text: String,
  allowed: fn() -> Bool,
) -> Nil {
  case context.media.speaker {
    None -> Nil
    Some(speaker) -> {
      use <- bool.guard(!allowed(), Nil)
      let id = "speech-" <> turn_id
      let said =
        speech_api.say(
          context,
          speaker,
          message.person_id,
          id:,
          text: shortened(text),
        )
      case said {
        Ok(sound) -> post(bot, message, sound, allowed)
        Error(model_media.AlreadyRequested) -> Nil
        Error(model_media.LimitReached) ->
          tell(bot, message, "a spend limit is reached", allowed)
        Error(model_media.InvalidRequest as refusal)
        | Error(model_media.TryAgain as refusal)
        | Error(model_media.NotPaid(..) as refusal)
        | Error(model_media.NoAnswer(..) as refusal) -> {
          let _ = log.failed(Error(string.inspect(refusal)), "a spoken answer")
          tell(bot, message, "the speech server gave no sound", allowed)
        }
      }
    }
  }
}

/// As much as is read at once, counted as the server counts.
fn shortened(text: String) -> String {
  text
  |> string.to_utf_codepoints
  |> list.take(model_media.text_limit)
  |> string.from_utf_codepoints
}

fn post(
  bot: Mattermost,
  message: Message,
  sound: BitArray,
  allowed: fn() -> Bool,
) -> Nil {
  let sent = case bot.api.upload(message.channel_id, "answer.mp3", sound) {
    Error(failure) -> Error(failure)
    Ok(upload) ->
      case allowed() {
        True -> bot.api.send(message.channel_id, "", [upload])
        False -> Ok(Nil)
      }
  }
  let _ =
    sent
    |> result.map_error(mattermost.api_failure_to_string)
    |> log.failed("a spoken answer")
  Nil
}

fn tell(
  bot: Mattermost,
  message: Message,
  why: String,
  allowed: fn() -> Bool,
) -> Nil {
  use <- bool.guard(!allowed(), Nil)
  let _ =
    bot.api.send(
      message.channel_id,
      "The answer was not spoken: " <> why <> ".",
      [],
    )
    |> result.map_error(mattermost.api_failure_to_string)
    |> log.failed("a reply")
  Nil
}
