//// The script of a run between the hub and an engine (ADR-0094): the claim of
//// the turn of the run names it, and the engine runs it before the model.

import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/context.{type Context}
import hub/reply
import storage
import triggers
import turn_sessions
import wisp.{type Response}

/// The longest that a script may run.
const timeout_seconds = 300

/// The fields that the claim of this turn adds: none unless its message is that
/// of a run with a script.
pub fn of_claim(
  context: Context,
  session_id: String,
  turn_id: String,
  next: fn(List(#(String, Json))) -> Response,
) -> Response {
  case script(context, session_id, turn_id) {
    Error(_) -> reply.problem("try_again", 503)
    Ok(None) -> next([])
    Ok(Some(script)) ->
      next([
        #(
          "script",
          json.object([
            #("command", json.string(script)),
            #("timeout_seconds", json.int(timeout_seconds)),
          ]),
        ),
      ])
  }
}

fn script(
  context: Context,
  session_id: String,
  turn_id: String,
) -> Result(Option(String), storage.Failure) {
  use scripts <- result.try(triggers.scripts(context.db, session_id))
  case scripts {
    [] -> Ok(None)
    _ -> {
      use request <- result.map(turn_sessions.message(
        context.db,
        session_id,
        turn_id,
      ))
      list.key_find(scripts, request) |> option.from_result
    }
  }
}
