//// Results and cards of the messages that came from Mattermost. They go only to
//// the direct channel of the message, and only while its account belongs to
//// the person who sent it. What was not posted is posted at a later pass.

import approvals
import gleam/bool
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import hub/access
import hub/answer
import hub/answer_note
import hub/approval_api
import hub/context.{type Context, type Mattermost}
import hub/mattermost/attachments
import hub/mattermost/confirm
import hub/mattermost/log
import hub/mattermost/question
import hub/mattermost/voice
import mattermost.{type Message}
import questions
import sessions

/// One pass over everything that waits. A message that fails holds up no other.
/// It ends when the pass is no longer `still_mine`.
pub fn deliver(
  context: Context,
  bot: Mattermost,
  still_mine: fn() -> Bool,
) -> Nil {
  case mattermost.pending(bot.store) |> log.failed("the pending results") {
    Error(_) -> Nil
    Ok(messages) ->
      list.each(messages, fn(message) {
        use <- bool.guard(!still_mine(), Nil)
        let _ = one(context, bot, message)
        Nil
      })
  }
}

fn one(
  context: Context,
  bot: Mattermost,
  message: Message,
) -> Result(Nil, log.Postponed) {
  use allowed <- result.try(still_theirs(context, bot, message))
  case allowed {
    False -> done(bot, message)
    True -> {
      use entries <- result.try(
        sessions.read_session(context.turns, session_id: message.session_id)
        |> log.failed("a session"),
      )
      case
        list.find(entries, fn(entry) { entry.sequence == message.sequence })
      {
        Ok(sessions.Entry(turn: Some(turn), text:, ..)) ->
          turn_state(context, bot, message, turn, voice.was_spoken(text))
        // It became a correction of a running turn.
        Ok(sessions.Entry(turn: None, correction: Some(sessions.Read), ..)) ->
          done(bot, message)
        Ok(sessions.Entry(turn: None, correction: Some(sessions.Unread), ..))
        | Ok(sessions.Entry(turn: None, correction: None, ..)) -> Ok(Nil)
        Error(Nil) -> log.missing("a message of a session")
      }
    }
  }
}

fn still_theirs(
  context: Context,
  bot: Mattermost,
  message: Message,
) -> Result(Bool, log.Postponed) {
  use person <- result.try(
    mattermost.person_of(bot.store, message.user_id)
    |> log.failed("the link of an account"),
  )
  case person == Some(message.person_id) {
    False -> Ok(False)
    True -> {
      use active <- result.try(
        context.is_active(message.person_id)
        |> log.failed("whether a person is active"),
      )
      use owner <- result.map(
        access.owner(context, message.session_id)
        |> log.failed("the owner of a session"),
      )
      active && owner == message.person_id
    }
  }
}

fn turn_state(
  context: Context,
  bot: Mattermost,
  message: Message,
  turn: sessions.Turn,
  spoken: Bool,
) -> Result(Nil, log.Postponed) {
  let finish = fn(text) { finish(context, bot, message, turn.turn_id, text) }
  case turn.state {
    sessions.Done(answer:, private_draft:) -> {
      let answer = answer_note.present(answer)
      let text = answered(bot.api.surface, answer, private_draft)
      use Nil <- result.map(finish(text))
      use <- bool.guard(!spoken, Nil)
      let said = answer.personal(answer) |> result.unwrap(answer)
      voice.answer(context, bot, message, turn.turn_id, said, fn() {
        still_theirs(context, bot, message) == Ok(True)
      })
    }
    sessions.Stopped -> finish("stopped")
    sessions.Failed(code:) -> finish("failed: " <> code)
    sessions.Waiting -> card(context, bot, message, turn.turn_id)
    sessions.Running | sessions.Stopping -> Ok(Nil)
  }
}

/// Model text goes into code blocks, as the web shows it as plain text: an
/// image or a link in it must not make anybody's client call an address.
fn answered(
  surface: mattermost.Surface,
  answer: String,
  private_draft: String,
) -> String {
  let text = answer.personal(answer) |> result.unwrap(answer)
  let draft = case private_draft {
    "" -> ""
    _ -> "\nPrivate draft:\n" <> mattermost.code_block(surface, private_draft)
  }
  mattermost.code_block(surface, text) <> draft
}

fn finish(
  context: Context,
  bot: Mattermost,
  message: Message,
  turn_id: String,
  text: String,
) -> Result(Nil, log.Postponed) {
  use _ <- result.try(send(bot, message, mattermost.limit(text)))
  use _ <- result.map(done(bot, message))
  attachments.send(context, bot, message, turn_id, fn() {
    still_theirs(context, bot, message) == Ok(True)
  })
}

fn done(bot: Mattermost, message: Message) -> Result(Nil, log.Postponed) {
  mattermost.done(bot.store, message.post_id) |> log.failed("a result")
}

fn send(
  bot: Mattermost,
  message: Message,
  text: String,
) -> Result(Nil, log.Postponed) {
  case bot.api.send(message.channel_id, text, []) {
    // It goes out when the account writes, so there is nothing to log.
    Error(failure) if failure == mattermost.outside_window -> Error(log.Waiting)
    sent ->
      sent
      |> result.map_error(mattermost.api_failure_to_string)
      |> log.failed("a result")
  }
}

/// One post for each question of the turn: to allow a call, or to choose.
fn card(
  context: Context,
  bot: Mattermost,
  message: Message,
  turn_id: String,
) -> Result(Nil, log.Postponed) {
  use found <- result.try(
    approval_api.card(context, turn_id) |> log.failed("a card"),
  )
  case found {
    Some(card) -> {
      let approvals.Question(request_id:, action_digest:, ..) = card.question
      let text = card_text(bot.api.surface, card)
      show(bot, message, request_id, action_digest, text)
    }
    None -> {
      use asked <- result.try(
        questions.open(context.db, turn_id) |> log.failed("a question"),
      )
      case asked {
        Some(asked) -> {
          let text = question.text(bot.api.surface, asked)
          show(bot, message, asked.id, "", text)
        }
        None -> Ok(Nil)
      }
    }
  }
}

/// Posts a card that is not the one that the person got last.
fn show(
  bot: Mattermost,
  message: Message,
  id: String,
  digest: String,
  text: String,
) -> Result(Nil, log.Postponed) {
  let shown = option.map(message.card, fn(card) { card.approval_id })
  use <- bool.guard(shown == Some(id), Ok(Nil))
  use _ <- result.try(send(bot, message, text))
  mattermost.card_sent(bot.store, message.post_id, id, digest)
  |> log.failed("a card")
}

fn card_text(surface: mattermost.Surface, card: approval_api.Card) -> String {
  let question = card.question
  let code = string.slice(question.request_id, 0, confirm.code_length)
  let warning = case card.earlier_calls {
    approval_api.OutcomeUnknown ->
      mattermost.strong(
        surface,
        "The outcome of an earlier call of this tool is unknown: it may have been sent.",
      )
      <> "\n"
    approval_api.OutcomesKnown -> ""
  }
  let text =
    approval_api.title(question)
    <> "\n"
    <> mattermost.code_block(surface, question.arguments)
    <> "\nAnswer before "
    <> question.expires_at
    <> "\n"
    <> warning
    <> "Reply `approve "
    <> code
    <> "` or `deny "
    <> code
    <> "`"
  // Nobody may approve what they cannot see whole.
  case mattermost.limit(text) == text {
    True -> text
    False ->
      "A confirmation is waiting that is too long to show here. Answer it on the web, in the conversation `"
      <> mattermost.conversation(surface)
      <> "`."
  }
}
