//// A model directive belongs to the person's post, not the message seen by
//// the agent. Files can supply neither the directive nor its line break.

import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context, type Mattermost}
import hub/mattermost/attachments
import hub/mattermost/log
import hub/mattermost/voice
import hub/message_intake
import hub/stored_model
import mattermost.{type Post}
import sessions

pub type Outcome {
  Accepted(sequence: Int)
  Refused(reason: String)
}

pub fn accept(
  context: Context,
  bot: Mattermost,
  post: Post,
  session_id: String,
  person: String,
) -> Result(Outcome, log.Postponed) {
  let #(requested, post) = directive(post)
  use <- bool.lazy_guard(
    requested != None && string.trim(post.message) == "",
    fn() { refused(context, bot.api.surface, sessions.EmptyText) },
  )
  let check = case post.files {
    [] -> Ok(Nil)
    _ -> before_download(context, session_id, requested)
  }
  case check {
    Error(reason) -> refused(context, bot.api.surface, reason)
    Ok(Nil) -> submit(context, bot, post, session_id, person, requested)
  }
}

fn submit(
  context: Context,
  bot: Mattermost,
  post: Post,
  session_id: String,
  person: String,
  requested: Option(String),
) -> Result(Outcome, log.Postponed) {
  use heard <- result.try(voice.hear(context, bot, post, person))
  use received <- result.try(case heard {
    voice.Words(text:) -> Ok(attachments.Received(text))
    voice.Refused(reason:) -> Ok(attachments.Refused(reason))
    voice.NotVoice ->
      attachments.receive(context, bot, post, session_id, person)
  })
  case received {
    attachments.Refused(reason:) -> Ok(Refused(reason))
    attachments.Received(text:) -> {
      let choice =
        message_intake.Choice(message_intake.Interactive(requested), None, None)
      case
        context.accept_with_choice(
          session_id,
          "mm-" <> post.id,
          text,
          person,
          choice,
        )
      {
        Ok(receipt) -> Ok(Accepted(receipt.sequence))
        Error(reason) -> refused(context, bot.api.surface, reason)
      }
    }
  }
}

fn directive(post: Post) -> #(Option(String), Post) {
  case post.message {
    "model: " <> rest ->
      case string.split_once(rest, "\n") {
        Ok(#(line, body)) -> {
          let name = string.trim(line)
          case
            name == ""
            || string.contains(name, " ")
            || string.contains(name, "\t")
          {
            True -> #(None, post)
            False -> #(Some(name), mattermost.Post(..post, message: body))
          }
        }
        Error(Nil) -> #(None, post)
      }
    _ -> #(None, post)
  }
}

/// An unreadable attachment must not turn a final refusal into a retry.
/// Never choose here: intake checks again under the message lock.
fn before_download(
  context: Context,
  session_id: String,
  requested: Option(String),
) -> Result(Nil, sessions.Refusal) {
  use name <- result.try(case stored_model.read(context.db, session_id) {
    Error(error) if error == sessions.UnknownSession ->
      case requested, context.additional_models {
        None, [] -> Ok(context.model)
        None, _ -> Error(sessions.ModelNotSelected)
        Some(name), _ -> Ok(name)
      }
    Error(error) -> Error(error)
    Ok(None) -> Error(sessions.ModelUnavailable)
    Ok(Some(name)) ->
      case requested {
        Some(other) if other != name -> Error(sessions.OtherModel)
        _ -> Ok(name)
      }
  })
  let available = context.model_names(context.model, context.additional_models)
  case list.contains(available, name) {
    True -> Ok(Nil)
    False -> Error(sessions.ModelUnavailable)
  }
}

fn choices(context: Context, surface: mattermost.Surface) -> String {
  let names = context.model_names(context.model, context.additional_models)
  "Put `model: NAME` on the first line and your message on the next line. Available models:\n"
  <> mattermost.code_block(surface, string.join(names, "\n"))
}

fn refused(
  context: Context,
  surface: mattermost.Surface,
  reason: sessions.Refusal,
) -> Result(Outcome, log.Postponed) {
  case reason {
    sessions.EmptyText -> Ok(Refused("the message has no text."))
    sessions.TextTooLong(..) -> Ok(Refused("the message is too long."))
    sessions.NullCharacter -> Ok(Refused("a null character."))
    sessions.RequestKeyReused -> Ok(Refused("this post was already received."))
    sessions.ModelNotSelected ->
      Ok(Refused("choose a model. " <> choices(context, surface)))
    sessions.OtherModel ->
      Ok(Refused(
        "you cannot change this conversation's model. Omit the model line to continue or start a new conversation on the web.",
      ))
    sessions.ModelUnavailable ->
      Ok(Refused(
        "the model is unavailable. If this conversation already has a model, ask an administrator or start a new conversation on the web. For a first message: "
        <> choices(context, surface),
      ))
    sessions.InvalidSessionId
    | sessions.InvalidRequestKey
    | sessions.InvalidTurnId
    | sessions.InvalidClaimKey
    | sessions.InvalidCode
    | sessions.InvalidSandboxName
    | sessions.InvalidClaimNumber
    | sessions.InvalidLease
    | sessions.InvalidSequence
    | sessions.EmptyAnswer
    | sessions.TurnIdReused
    | sessions.UnknownMessage
    | sessions.UnknownTurn
    | sessions.UnknownSession
    | sessions.NotClaimed
    | sessions.ClaimLost
    | sessions.TurnFinished
    | sessions.TurnStopped
    | sessions.StopNotRequested
    | sessions.ClaimFinished
    | sessions.TryAgain
    | sessions.StoreDefect(_) -> log.failed(Error(reason), "a message")
  }
}
