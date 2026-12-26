//// Adapter from the usage module to the meter port. The slice decides; this
//// file only converts its types.

import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import models/complete/series
import models/ports
import pog
import storage
import usage

/// Checks budgets only. Nothing asks whether the turn may still spend.
pub fn meter(store: usage.Store) -> ports.Meter {
  ports.Meter(
    reserve: fn(request) { reserve(store, request, []) },
    mark_sent: fn(id, in_time) {
      case series.check_time(in_time) {
        Ok(Nil) -> mark_sent(store, id)
        Error(reason) -> {
          use _ <- result.try(
            usage.release(store, request_id: id)
            |> result.map_error(meter_error),
          )
          Error(reason)
        }
      }
    },
    settle: fn(request_id, measured) { settle(store, request_id, measured) },
    sent_age_ms: fn(request_id) { sent_age_ms(store, request_id) },
  )
}

/// Check authority under the same lock as each admission decision. Neither
/// the provider nor the subsequent settlement runs under that lock. `shares`
/// runs under it when money is reserved, and answers with the accounts that the
/// request counts for. The send that follows counts for the same ones.
/// `admitted` joins the transaction that admits the send. `refused` hears the
/// fixed code of a reservation that money or a cap refused, after its rollback.
///
/// When the lock no longer lets the send go out (the turn was stopped or has
/// ended, or the claim was lost), nothing was sent under the id, so its
/// reservation is released at once. A new owner of a lost claim that asks under
/// the same id hears `AlreadyReleased` and passes on to the next one. The answer
/// stays the refusal of the lock; `unreturned` hears why the money stayed held,
/// until the maintenance returns it.
pub fn guarded_meter(
  db: pog.Connection,
  lock: fn(pog.Connection) -> Result(Nil, ports.MeterError),
  shares: fn(pog.Connection) -> Result(List(String), ports.MeterError),
  admitted: fn(pog.Connection) -> Result(Nil, ports.MeterError),
  refused: fn(String) -> Nil,
  unreturned: fn(String) -> Nil,
) -> ports.Meter {
  let store = usage.postgres(db)
  ports.Meter(
    reserve: fn(request) {
      let outcome = {
        use tx <- storage.transaction(db, on_failure: failed)
        use _ <- result.try(lock(tx))
        use shares <- result.try(shares(tx))
        reserve(usage.admission_in(store, tx), request, shares)
      }
      case outcome {
        Error(error) ->
          case cap_code(error) {
            Some(code) -> refused(code)
            None -> Nil
          }
        Ok(Nil) -> Nil
      }
      outcome
    },
    mark_sent: fn(id, in_time) {
      let outcome = {
        use _ <- result.try(series.check_time(in_time))
        use tx <- storage.transaction(db, on_failure: failed)
        use _ <- result.try(lock(tx))
        use _ <- result.try(mark_sent(usage.admission_in(store, tx), id))
        use _ <- result.try(admitted(tx))
        series.check_time(in_time)
      }
      // A lock or time refusal rolls back the mark before release. Only
      // an unsent reservation can be returned, even with a competing sender.
      case outcome {
        Error(ports.AdmissionDenied(..)) -> give_back(store, id, unreturned)
        Ok(Nil)
        | Error(ports.BudgetExhausted)
        | Error(ports.PersonLimitReached)
        | Error(ports.TeamLimitReached)
        | Error(ports.KeyLimitReached)
        | Error(ports.TurnLimitReached)
        | Error(ports.TurnRequestsExhausted)
        | Error(ports.RequestIdReused)
        | Error(ports.AlreadyRequested)
        | Error(ports.AlreadyReleased)
        | Error(ports.AlreadySettled)
        | Error(ports.MeterUnavailable)
        | Error(ports.MeterRefused(..)) -> Nil
      }
      outcome
    },
    settle: fn(id, measured) { settle(store, id, measured) },
    sent_age_ms: fn(id) {
      // Only an already sent request reaches this check. Even if the spare
      // was removed, its reservation rules out abandoning the primary.
      use reserved <- result.try(
        usage.has_reservation(db, series.spare_id(id))
        |> result.replace_error(ports.MeterUnavailable),
      )
      case reserved {
        True -> Error(ports.AlreadyRequested)
        False -> sent_age_ms(store, id)
      }
    },
  )
}

fn give_back(
  store: usage.Store,
  request_id: String,
  unreturned: fn(String) -> Nil,
) -> Nil {
  case usage.release(store, request_id:) {
    // Another engine with the same id sent it, or it is returned already.
    Ok(usage.Done)
    | Ok(usage.Repeated)
    | Error(usage.AlreadySent)
    | Error(usage.AlreadySettled)
    | Error(usage.AlreadyReleased) -> Nil
    Error(usage.Invalid(_) as refusal)
    | Error(usage.LimitReached(_) as refusal)
    | Error(usage.Failed(_) as refusal)
    | Error(usage.UnknownBudget as refusal)
    | Error(usage.BudgetExhausted as refusal)
    | Error(usage.TurnLimitReached as refusal)
    | Error(usage.TurnRequestsExhausted as refusal)
    | Error(usage.RequestIdReused as refusal)
    | Error(usage.UnknownRequest as refusal)
    | Error(usage.NotSent as refusal)
    | Error(usage.SettledDifferently as refusal)
    | Error(usage.TryAgain as refusal) -> unreturned(string.inspect(refusal))
  }
}

/// The fixed code of a refusal by money or a cap. None for any other error.
fn cap_code(error: ports.MeterError) -> Option(String) {
  case error {
    ports.BudgetExhausted -> Some("budget_exhausted")
    ports.PersonLimitReached -> Some("person_limit_reached")
    ports.TeamLimitReached -> Some("team_limit_reached")
    ports.KeyLimitReached -> Some("key_limit_reached")
    ports.TurnLimitReached -> Some("turn_limit_reached")
    ports.TurnRequestsExhausted -> Some("turn_request_limit_reached")
    ports.AdmissionDenied(..)
    | ports.RequestIdReused
    | ports.AlreadyRequested
    | ports.AlreadySettled
    | ports.AlreadyReleased
    | ports.MeterUnavailable
    | ports.MeterRefused(..) -> None
  }
}

fn failed(error: storage.Failure) -> ports.MeterError {
  case error {
    storage.Unavailable -> ports.MeterUnavailable
    storage.Constraint(name) -> ports.MeterRefused("constraint " <> name)
    storage.Defect(detail) -> ports.MeterRefused(detail)
  }
}

fn reserve(
  store: usage.Store,
  request: ports.Reserve,
  shares: List(String),
) -> Result(Nil, ports.MeterError) {
  usage.reserve(
    store,
    request_id: request.request_id,
    turn_id: request.turn_id,
    account: request.account,
    period: request.period,
    route: request.route,
    request_digest: request.request_digest,
    price_version: request.price_version,
    maximum_micro: request.maximum_micro,
    turn_limit_micro: request.turn_limit_micro,
    turn_request_limit: request.turn_request_limit,
    shares:,
  )
  |> result.map(step)
  |> result.map_error(meter_error)
}

fn mark_sent(
  store: usage.Store,
  request_id: String,
) -> Result(Nil, ports.MeterError) {
  usage.mark_sent(store, request_id: request_id)
  |> result.map_error(meter_error)
}

fn sent_age_ms(
  store: usage.Store,
  request_id: String,
) -> Result(Int, ports.MeterError) {
  usage.sent_age_ms(store, request_id: request_id)
  |> result.map_error(meter_error)
}

fn settle(
  store: usage.Store,
  request_id: String,
  measured: ports.Usage,
) -> Result(Nil, ports.MeterError) {
  usage.settle(
    store,
    request_id: request_id,
    model_actual: measured.model_actual,
    input_tokens: measured.input_tokens,
    output_tokens: measured.output_tokens,
    cached_input_tokens: measured.cache.read_tokens,
    cache_write_tokens: measured.cache.write_tokens,
    cost_micro: measured.cost_micro,
  )
  |> result.map(step)
  |> result.map_error(meter_error)
}

/// A written step and a repeated one are both success.
fn step(outcome: usage.Outcome) -> Nil {
  case outcome {
    usage.Done -> Nil
    usage.Repeated -> Nil
  }
}

fn meter_error(refusal: usage.Refusal) -> ports.MeterError {
  case refusal {
    usage.Invalid(field:) -> ports.MeterRefused(detail: "invalid " <> field)
    usage.UnknownBudget -> ports.MeterRefused(detail: "unknown budget")
    usage.BudgetExhausted -> ports.BudgetExhausted
    usage.LimitReached(account: "person/" <> _) -> ports.PersonLimitReached
    usage.LimitReached(account: "team/" <> _) -> ports.TeamLimitReached
    usage.LimitReached(account: "key/" <> _) -> ports.KeyLimitReached
    usage.LimitReached(account:) ->
      ports.MeterRefused(detail: "limit of " <> account)
    usage.TurnLimitReached -> ports.TurnLimitReached
    usage.TurnRequestsExhausted -> ports.TurnRequestsExhausted
    usage.RequestIdReused -> ports.RequestIdReused
    usage.UnknownRequest -> ports.MeterRefused(detail: "unknown request")
    usage.NotSent -> ports.MeterRefused(detail: "not sent")
    usage.AlreadySent -> ports.AlreadyRequested
    usage.AlreadySettled -> ports.AlreadySettled
    usage.AlreadyReleased -> ports.AlreadyReleased
    usage.SettledDifferently ->
      ports.MeterRefused(detail: "settled differently")
    usage.TryAgain -> ports.MeterUnavailable
    usage.Failed(detail:) -> ports.MeterRefused(detail: detail)
  }
}
