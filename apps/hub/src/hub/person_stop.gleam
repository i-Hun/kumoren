//// A person's Stop, whether from a conversation route or a chat command.

import gleam/result
import hub/context.{type Context}
import sessions
import storage
import trigger_wakes

/// A stopped sandbox must not wake the conversation back up.
pub fn stop_turn(
  context: Context,
  session_id: String,
  turn_id: String,
) -> Result(sessions.StopOutcome, sessions.Refusal) {
  use outcome <- result.try(sessions.stop_turn(
    context.turns,
    session_id:,
    turn_id:,
  ))
  case trigger_wakes.stop(context.db, session_id) {
    Ok(Nil) -> Ok(outcome)
    Error(storage.Unavailable) -> Error(sessions.TryAgain)
    Error(storage.Constraint(why)) | Error(storage.Defect(why)) ->
      Error(sessions.StoreDefect("stop wakes: " <> why))
  }
}
