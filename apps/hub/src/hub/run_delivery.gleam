//// The result of a run of a trigger in the chat of its person (ADR-0094). The
//// message of the run is kept as a post of the chat that waits for its result,
//// so the pass that brings results back sends it (ADR-0055). What became of it
//// is kept with the run, where the person sees it.

import gleam/int
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/mattermost/log
import mattermost
import triggers

/// What the agent answers when a run that reports only news has none.
const nothing = "NOTHING TO REPORT"

/// Part of the message of a run that reports only news.
pub const ask_for_silence =
  "\n\nIf there is nothing to report, answer with exactly: " <> nothing

/// How long a result that the chat does not take is sent again.
pub const gives_up_after_seconds = 21_600

const prefix = "run-"

/// The run behind a post of the chat.
pub type Run {
  Run(
    trigger_id: String,
    slot: Int,
    name: String,
    team: Option(String),
    report: triggers.Report,
  )
}

/// Why this person cannot get reports in the chat now.
pub type NotReady {
  /// A fixed code.
  NotReady(code: String)
  NotRead
}

/// Asked before a trigger is made that reports to the chat.
pub fn ready(
  context: Context,
  person_id: String,
  report: triggers.Report,
) -> Result(Nil, NotReady) {
  case report == triggers.kept, context.mattermost {
    True, _ -> Ok(Nil)
    False, None -> Error(NotReady("no_chat"))
    False, Some(bot) ->
      case mattermost.chat_of(bot.store, person_id) {
        Ok(Some(_)) -> Ok(Nil)
        Ok(None) -> Error(NotReady("chat_not_linked"))
        Error(_) -> Error(NotRead)
      }
  }
}

/// The chat could not be read or written: worth another try.
pub type NotKept {
  NotKept
}

/// Has the result of the message `sequence` of this session sent to the chat,
/// and says what became of that so far: none when the trigger keeps its results.
pub fn start(
  context: Context,
  waiting: triggers.Waiting,
  session_id: String,
  sequence: Int,
) -> Result(Option(triggers.Delivery), NotKept) {
  case waiting.report == triggers.kept, context.mattermost {
    True, _ -> Ok(None)
    False, None -> Ok(Some(triggers.Failed("no_chat")))
    False, Some(bot) -> {
      use chat <- result.try(
        mattermost.chat_of(bot.store, waiting.person_id)
        |> result.replace_error(NotKept),
      )
      case chat {
        None -> Ok(Some(triggers.Failed("chat_not_linked")))
        Some(#(account, channel)) ->
          mattermost.accepted(
            bot.store,
            prefix <> waiting.trigger_id <> "-" <> int.to_string(waiting.slot),
            channel,
            account,
            waiting.person_id,
            session_id,
            sequence,
          )
          |> result.replace(Some(triggers.Pending("")))
          |> result.replace_error(NotKept)
      }
    }
  }
}

/// The run of a post, none for a post that a person wrote.
pub fn of(
  context: Context,
  post_id: String,
) -> Result(Option(Run), log.Postponed) {
  case parts(post_id) {
    Error(NotARun) -> Ok(None)
    Ok(#(trigger_id, slot)) -> {
      use found <- result.map(
        triggers.reported(context.db, trigger_id) |> log.failed("a run"),
      )
      option.map(found, fn(found) {
        Run(
          trigger_id:,
          slot:,
          name: found.name,
          team: found.team,
          report: found.report,
        )
      })
    }
  }
}

/// The post is one that a person wrote.
type NotARun {
  NotARun
}

fn parts(post_id: String) -> Result(#(String, Int), NotARun) {
  case string.split(post_id, "-") {
    ["run", trigger_id, slot] ->
      int.parse(slot)
      |> result.map(fn(slot) { #(trigger_id, slot) })
      |> result.replace_error(NotARun)
    _ -> Error(NotARun)
  }
}

/// Whether this answer of the run is not to be sent.
pub fn is_nothing(run: Run, answer: String) -> Bool {
  let said = string.uppercase(string.trim(answer))
  run.report == triggers.chat_if_news
  && { said == "" || said == nothing || said == nothing <> "." }
}

pub fn record(
  context: Context,
  run: Run,
  delivery: triggers.Delivery,
) -> Result(Nil, log.Postponed) {
  triggers.deliver(
    context.db,
    trigger_id: run.trigger_id,
    slot: run.slot,
    delivery:,
  )
  |> log.failed("the delivery of a run")
}

/// A send that did not work. `True` when it has not worked for so long that it
/// is given up.
pub fn not_sent(context: Context, run: Run) -> Bool {
  let seconds =
    triggers.failing(context.db, run.trigger_id, run.slot, "not_sent")
    |> log.failed("the delivery of a run")
  case seconds {
    Ok(seconds) -> seconds > gives_up_after_seconds
    Error(_) -> False
  }
}
