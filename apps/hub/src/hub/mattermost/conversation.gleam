//// The conversation of a person that the posts of the bot open, one for each
//// chat.

import gleam/list
import gleam/option.{None, Some}
import gleam/result
import hub/access
import hub/access_record
import hub/context.{type Context, type Mattermost}
import hub/mattermost/log
import hub/person_stop
import mattermost
import sessions

pub fn open(
  context: Context,
  bot: Mattermost,
  person: String,
) -> Result(String, log.Postponed) {
  let name = mattermost.conversation(bot.api.surface)
  let found = access.conversation(context, person, name)
  // A permission that cannot be recorded is not given: the post is retried.
  use _ <- result.try(
    access_record.conversation(context, person, found)
    |> log.failed("the access to the conversation"),
  )
  found |> log.failed("the conversation")
}

/// Stops what runs there, as the button of the web does. The answer is what to
/// tell the person.
pub fn stop(
  context: Context,
  bot: Mattermost,
  person: String,
) -> Result(String, log.Postponed) {
  use session_id <- result.try(open(context, bot, person))
  use entries <- result.try(entries(context, session_id))
  let running =
    list.filter_map(entries, fn(entry) {
      case entry.turn {
        None -> Error(Nil)
        Some(sessions.Turn(turn_id:, state:)) ->
          case state {
            sessions.Running | sessions.Waiting | sessions.Stopping ->
              Ok(turn_id)
            sessions.Done(..) | sessions.Stopped | sessions.Failed(..) ->
              Error(Nil)
          }
      }
    })
  use _ <- result.map(
    list.try_each(running, fn(turn_id) {
      let stopped = person_stop.stop_turn(context, session_id, turn_id)
      // `TurnFinished`: it ended meanwhile.
      case stopped == Error(sessions.TurnFinished) {
        True -> Ok(Nil)
        False -> log.failed(stopped, "a stop") |> result.replace(Nil)
      }
    }),
  )
  case running {
    [] -> "Nothing is running."
    [_, ..] -> "Stopping."
  }
}

fn entries(
  context: Context,
  session_id: String,
) -> Result(List(sessions.Entry), log.Postponed) {
  let found = sessions.read_session(context.turns, session_id:)
  // Nothing was ever written there.
  case found == Error(sessions.UnknownSession) {
    True -> Ok([])
    False -> log.failed(found, "a session")
  }
}
