//// Results and cards of the messages that came from Mattermost, and of the runs
//// of triggers that report to the chat (ADR-0094). They go only to the direct
//// channel of the message, and only while its account belongs to the person who
//// sent it. What was not posted is posted at a later pass.

import approvals
import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/access
import hub/answer
import hub/approval_api
import hub/context.{type Context, type Mattermost}
import hub/mattermost/attachments
import hub/mattermost/confirm
import hub/mattermost/log
import hub/mattermost/question
import hub/mattermost/voice
import hub/run_delivery
import mattermost.{type Message}
import questions
import rights
import sessions
import triggers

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
  use run <- result.try(run_delivery.of(context, message.post_id))
  use allowed <- result.try(still_theirs(context, bot, message, run))
  case allowed {
    False -> dropped(context, bot, message, run, "chat_not_linked")
    True -> {
      use entries <- result.try(
        sessions.read_session(context.turns, session_id: message.session_id)
        |> log.failed("a session"),
      )
      case
        list.find(entries, fn(entry) { entry.sequence == message.sequence })
      {
        Ok(sessions.Entry(turn: Some(turn), text:, ..)) ->
          turn_state(context, bot, message, run, turn, voice.was_spoken(text))
        Ok(sessions.Entry(turn: None, correction: Some(sessions.Read), ..)) ->
          dropped(context, bot, message, run, "joined_a_working_turn")
        Ok(sessions.Entry(turn: None, correction: Some(sessions.Cancelled), ..)) ->
          dropped(context, bot, message, run, "message_cancelled")
        Ok(sessions.Entry(turn: None, correction: Some(sessions.Unread), ..))
        | Ok(sessions.Entry(turn: None, correction: None, ..)) -> Ok(Nil)
        Error(Nil) -> log.missing("a message of a session")
      }
    }
  }
}

/// Nothing of this message goes to the chat.
fn dropped(
  context: Context,
  bot: Mattermost,
  message: Message,
  run: Option(run_delivery.Run),
  why: String,
) -> Result(Nil, log.Postponed) {
  use Nil <- result.try(case run {
    Some(run) -> run_delivery.record(context, run, triggers.Failed(why))
    None -> Ok(Nil)
  })
  done(bot, message)
}

/// The account is still of the person, and a run of a team still has them in it.
fn still_theirs(
  context: Context,
  bot: Mattermost,
  message: Message,
  run: Option(run_delivery.Run),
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
      use owner <- result.try(
        access.owner(context, message.session_id)
        |> log.failed("the owner of a session"),
      )
      use member <- result.map(in_team(context, message.person_id, run))
      active && owner == message.person_id && member
    }
  }
}

fn in_team(
  context: Context,
  person_id: String,
  run: Option(run_delivery.Run),
) -> Result(Bool, log.Postponed) {
  case run {
    Some(run_delivery.Run(team: Some(team), ..)) ->
      case context.conversations.may_use(person_id, "team/" <> team) {
        Ok(_) -> Ok(True)
        Error(rights.TryAgain) ->
          log.failed(Error(rights.TryAgain), "the team of a run")
        Error(rights.NotFound)
        | Error(rights.Denied)
        | Error(rights.Invalid(..))
        | Error(rights.TeamExists)
        | Error(rights.RoleChanged)
        | Error(rights.LastAdministrator)
        | Error(rights.AdministratorExists)
        | Error(rights.Failed(..)) -> Ok(False)
      }
    Some(run_delivery.Run(team: None, ..)) | None -> Ok(True)
  }
}

fn turn_state(
  context: Context,
  bot: Mattermost,
  message: Message,
  run: Option(run_delivery.Run),
  turn: sessions.Turn,
  spoken: Bool,
) -> Result(Nil, log.Postponed) {
  // A run was not asked for just now, so its result says whose it is. The name
  // is text of the person or of the model, so it goes into a block too.
  let title = case run {
    Some(run) -> mattermost.code_block(bot.api.surface, run.name) <> "\n"
    None -> ""
  }
  let finish = fn(text) {
    finish(context, bot, message, run, turn.turn_id, title <> text)
  }
  case turn.state {
    sessions.Done(answer:, private_draft:) -> {
      let silent = case run {
        Some(run) -> is_silent(run, answer, private_draft)
        None -> False
      }
      case run, silent {
        Some(run), True -> {
          use Nil <- result.try(run_delivery.record(
            context,
            run,
            triggers.Silent,
          ))
          done(bot, message)
        }
        _, _ -> {
          let text = answered(bot.api.surface, answer, private_draft)
          use Nil <- result.map(finish(text))
          use <- bool.guard(!spoken, Nil)
          let said = answer.personal(answer) |> result.unwrap(answer)
          voice.answer(context, bot, message, turn.turn_id, said, fn() {
            still_theirs(context, bot, message, run) == Ok(True)
          })
        }
      }
    }
    sessions.Stopped -> finish("stopped")
    sessions.Failed(code:) -> finish("failed: " <> code)
    sessions.Waiting -> card(context, bot, message, turn.turn_id)
    sessions.Running | sessions.Stopping -> Ok(Nil)
  }
}

fn is_silent(
  run: run_delivery.Run,
  answer: String,
  private_draft: String,
) -> Bool {
  let text = answer.personal(answer) |> result.unwrap(answer)
  private_draft == "" && run_delivery.is_nothing(run, text)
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
  run: Option(run_delivery.Run),
  turn_id: String,
  text: String,
) -> Result(Nil, log.Postponed) {
  case send(bot, message, mattermost.limit(text)) {
    Ok(Nil) -> {
      // The chat already took it. Do not send it again if recording fails.
      let _ = case run {
        Some(run) -> run_delivery.record(context, run, triggers.Delivered)
        None -> Ok(Nil)
      }
      use _ <- result.map(done(bot, message))
      attachments.send(context, bot, message, turn_id, fn() {
        still_theirs(context, bot, message, run) == Ok(True)
      })
    }
    Error(postponed) ->
      case run {
        Some(run) -> not_sent(context, bot, message, run, postponed)
        None -> Error(postponed)
      }
  }
}

/// The person sees on the run that its result is not there.
fn not_sent(
  context: Context,
  bot: Mattermost,
  message: Message,
  run: run_delivery.Run,
  postponed: log.Postponed,
) -> Result(Nil, log.Postponed) {
  case postponed {
    // It is sent when the person writes, however long that takes.
    log.Waiting -> {
      use Nil <- result.try(run_delivery.record(
        context,
        run,
        triggers.Pending("waits_for_you"),
      ))
      Error(postponed)
    }
    log.StepFailed(..) | log.NoAnswer ->
      case run_delivery.not_sent(context, run) {
        True -> dropped(context, bot, message, Some(run), "not_sent")
        False -> Error(postponed)
      }
  }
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
