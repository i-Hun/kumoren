//// What the next model request of a turn holds: the earlier exchanges of the
//// conversation and the working copy of the turn, within the input limit.

import gleam/bool
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import history
import hub/answer
import hub/context.{type Context}
import hub/model_profile
import hub/model_receipt
import hub/model_setting
import models
import pog
import sessions
import storage
import usage

/// `billed` is the turn whose limits the requests of `turn` count against.
/// A correction changes the input of a reserved reply or an unpublished
/// checkpoint. The caller holds the claim while it reads both journals.
pub fn pinned(
  tx: pog.Connection,
  billed: String,
  turn: String,
) -> Result(Bool, storage.Failure) {
  use count <- result.try(history.reply_count(tx, turn))
  let next = turn <> "/model-" <> int.to_string(count + 1)
  use attempts <- result.try(usage.attempts(tx, billed, turn))
  use <- bool.guard(
    list.any(attempts, fn(attempt) { attempt.request_id == next }),
    Ok(True),
  )
  use saved <- result.try(models.has_answer(tx, next))
  use <- bool.guard(saved, Ok(True))
  // Cuts advance strictly. Both paths publish under the same summary key;
  // retries have a slash suffix and always have a base reservation.
  let cut =
    list.fold(attempts, 0, fn(latest, attempt) {
      case string.split_once(attempt.request_id, "/") {
        Ok(#(_, "handoff-" <> suffix)) | Ok(#(_, "summary-" <> suffix)) ->
          case int.parse(suffix) {
            Ok(number) -> int.max(latest, number)
            Error(Nil) -> latest
          }
        _ -> latest
      }
    })
  use <- bool.guard(cut == 0, Ok(False))
  use published <- result.map(history.has_batch(
    tx,
    turn,
    "summary-" <> int.to_string(cut),
  ))
  !published
}

/// How dense the newest request before reply `number + 1` was, as the provider
/// counted it: the request of reply `number` of the turn, or before the first
/// reply the last one of the turn before. Later answers do not count, so a plan
/// repeats after a restart.
fn density(
  context: Context,
  turn_id: String,
  number: Int,
) -> Result(Option(history.Density), storage.Failure) {
  use request <- result.try(case number {
    0 -> {
      use previous <- result.try(sessions.previous_turn(context.db, turn_id))
      case previous {
        None -> Ok(None)
        Some(turn) -> {
          use count <- result.map(history.reply_count(context.db, turn))
          Some(#(turn, count))
        }
      }
    }
    _ -> Ok(Some(#(turn_id, number)))
  })
  case request {
    None -> Ok(None)
    Some(#(turn, reply)) -> {
      use found <- result.map(models.last_input(
        context.db,
        turn <> "/model-" <> int.to_string(reply),
        models.name(context.route),
      ))
      option.map(found, fn(input) { history.Density(input.0, input.1) })
    }
  }
}

/// Previous turns can measure earlier exchanges, but not this turn's tools.
fn window(
  context: Context,
  turn_id: String,
  replies: Int,
  tools_bytes: Int,
) -> Result(#(Int, Option(history.Density)), storage.Failure) {
  use measured <- result.map(density(context, turn_id, replies))
  let tools = case replies {
    0 -> tools_bytes
    _ -> history.weigh(tools_bytes, measured)
  }
  #(context.input_tokens - tools, measured)
}

/// Paid summaries use the same plan under a claim lock, with both stores on `tx`.
pub fn plan(
  context: Context,
  turn_id: String,
  tools_bytes: Int,
) -> Result(history.Context, history.Refusal) {
  use #(prepared, _) <- result.map(plan_with_limit(
    context,
    turn_id,
    tools_bytes,
  ))
  prepared
}

/// The status line needs the same full input limit that sized the working copy.
pub fn plan_with_limit(
  context: Context,
  turn_id: String,
  tools_bytes: Int,
) -> Result(#(history.Context, Int), history.Refusal) {
  use prior <- result.try(
    sessions.prior_exchanges(context.db, turn_id)
    |> result.map_error(refusal),
  )
  let exchanges = checked(context, prior.exchanges)
  use replies <- result.try(
    history.reply_count(context.db, turn_id) |> result.map_error(refusal),
  )
  use #(limit, density) <- result.try(
    window(context, turn_id, replies, tools_bytes) |> result.map_error(refusal),
  )
  let within = fn(input_tokens) {
    history.prepare_context(
      context.history,
      turn_id:,
      summary: prior.summary,
      said: prior.said,
      exchanges:,
      input_tokens:,
      full_tokens: limit,
      result_bytes: result_bytes(context),
      image_tokens: models.image_tokens(context.route),
      density:,
    )
  }
  // The configured input already excludes the maximum output. Leave room
  // for another batch, the previous status line and the handoff as well.
  case
    models.cacheable(context.route)
    && context.model_profile == model_profile.Free
    && limit >= 4096
  {
    True ->
      case within(limit * 2 / 3) {
        Ok(history.Summarize(through:, ..)) as early if through > 0 -> early
        Ok(history.Ready(..)) as ready -> ready
        Ok(history.TooLarge(..)) | Ok(history.Summarize(..)) -> within(limit)
        Error(reason) -> Error(reason)
      }
    False -> model_profile.plan(context.model_profile, limit, within)
  }
  |> result.map(fn(prepared) { #(prepared, limit) })
}

pub type Snapshots {
  Snapshots(
    previous: List(history.Message),
    used: Int,
    limit: Int,
    full: List(history.Message),
  )
}

/// Rebuild the paid request with the measurements available before its reply,
/// and the current copy with those available since.
pub fn snapshots(
  context: Context,
  turn_id: String,
  number: Int,
  tools_bytes: Int,
  before: List(history.Recorded),
  events: List(history.Recorded),
) -> Result(Option(Snapshots), storage.Failure) {
  use #(limit, earlier) <- result.try(window(
    context,
    turn_id,
    number - 1,
    tools_bytes,
  ))
  use #(now, latest) <- result.try(window(context, turn_id, number, tools_bytes))
  use past <- result.map(sessions.prior_exchanges(context.db, turn_id))
  let exchanges = checked(context, past.exchanges)
  let project = fn(rows, limit, density) {
    history.snapshot(
      rows,
      past.summary,
      past.said,
      exchanges,
      limit,
      result_bytes(context),
      models.image_tokens(context.route),
      density,
    )
  }
  case project(before, limit, earlier), project(events, now, latest) {
    Ok(#(previous, used)), Ok(#(full, _)) ->
      Some(Snapshots(previous, used, limit, full))
    _, _ -> None
  }
}

fn checked(
  context: Context,
  exchanges: List(#(Int, List(String), String)),
) -> List(#(Int, List(String), String)) {
  let spare = model_setting.spare_for(context.additional_models, context.model)
  list.map(exchanges, fn(exchange) {
    let #(sequence, question, stored) = exchange
    // A comparison is itself structured content with checked citations.
    let text = case answer.personal(stored) {
      Ok(text) ->
        case spare {
          Some(model) -> model_receipt.for_context(text, model.model)
          None -> text
        }
      Error(_) -> stored
    }
    #(sequence, question, text)
  })
}

/// The longest tool result that the model sees in full.
pub fn result_bytes(context: Context) -> Int {
  model_profile.result_bytes(context.model_profile, context.input_tokens)
}

/// A failure of the database in the words of the history.
pub fn refusal(failure: storage.Failure) -> history.Refusal {
  case failure {
    storage.Unavailable -> history.TryAgain
    storage.Constraint(name:) -> history.Failed("constraint " <> name)
    storage.Defect(detail:) -> history.Failed(detail)
  }
}
