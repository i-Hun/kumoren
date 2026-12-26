//// The check command of a goal between the hub and an engine: the claim of the
//// turn of a cycle names it, and `finish` of the turn brings what it gave. The
//// engine runs it outside the model.

import gleam/bool
import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/context.{type Context}
import hub/reply
import hub/team_board/shared
import identity
import sessions
import task_goals
import wisp.{type Response}

/// The longest that the command may run.
const timeout_seconds = 300

/// The fields that the claim of this turn adds: none unless it is the turn of a
/// cycle of a goal with a command.
pub fn of_claim(
  context: Context,
  session_id: String,
  turn_id: String,
  next: fn(List(#(String, Json))) -> Response,
) -> Response {
  case command(context, session_id, turn_id) {
    Error(_) -> reply.problem("try_again", 503)
    Ok(None) -> next([])
    Ok(Some(command)) ->
      next([
        #(
          "check",
          json.object([
            #("command", json.string(command)),
            #("timeout_seconds", json.int(timeout_seconds)),
          ]),
        ),
      ])
  }
}

fn command(
  context: Context,
  session_id: String,
  turn_id: String,
) -> Result(Option(String), shared.Problem) {
  let goals = shared.goals(context)
  use latest <- result.try(
    task_goals.latest_in(goals, session_id) |> shared.refusable,
  )
  case latest {
    None -> Ok(None)
    Some(#(key, sequence)) -> {
      use plan <- result.try(
        task_goals.plan(goals, key.task_id) |> shared.refusable,
      )
      use entries <- result.map(
        sessions.read_session(context.turns, session_id:)
        |> result.map_error(shared.Turn),
      )
      let mine =
        list.find(entries, fn(entry) { sequence == Some(entry.sequence) })
      let ours =
        list.any(entries, fn(entry) {
          option.map(entry.turn, fn(turn) { turn.turn_id }) == Some(turn_id)
          && {
            sequence == None
            || sequence == Some(entry.sequence)
            // The same message sent again, not yet written down.
            || result.map(mine, fn(mine) {
              mine.correction != Some(sessions.Cancelled)
              && entry.sequence > mine.sequence
              && entry.text == mine.text
            })
            == Ok(True)
          }
        })
      use goal <- option.then(plan.goal)
      use <- bool.guard(!ours, None)
      case goal.check {
        task_goals.Command(command) -> Some(command)
        task_goals.Judge -> None
      }
    }
  }
}

/// The `check` of a `finish` body.
pub fn reported(
  next: fn(Option(task_goals.CommandResult)) -> Decoder(a),
) -> Decoder(a) {
  let result = {
    use exit_code <- decode.field("exit_code", decode.int)
    use output <- decode.field("output", decode.string)
    decode.success(task_goals.CommandResult(exit_code:, output:))
  }
  decode.optional_field("check", None, decode.optional(result), next)
}

/// Kept before the turn ends, and only from the engine that still holds it.
/// Every `finish` of that engine replaces what an earlier one brought, also with
/// nothing: a refused `finish` must not pass a later one.
pub fn keep(
  context: Context,
  grant: identity.Grant,
  check: Option(task_goals.CommandResult),
  next: fn() -> Response,
) -> Response {
  let held =
    sessions.renew_claim(
      context.turns,
      turn_id: grant.turn_id,
      claim_number: grant.claim_number,
      lease_seconds: context.claim_seconds,
    )
  case held {
    // Without the claim nothing is kept, and the end of the turn says why.
    Error(refusal) ->
      case refusal == sessions.TryAgain {
        True -> reply.problem("try_again", 503)
        False -> next()
      }
    Ok(Nil) ->
      case
        task_goals.save_command(
          task_goals.postgres(context.db),
          grant.turn_id,
          check,
        )
      {
        Ok(Nil) -> next()
        Error(_) -> reply.problem("try_again", 503)
      }
  }
}
