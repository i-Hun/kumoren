//// Lets a paused trigger go on.

import gleam/option.{None, Some}
import gleam/result
import pog
import storage
import triggers/domain
import triggers/manage/postgres as manage

/// Why a trigger did not go on.
pub type NotResumed {
  Unknown
  /// The expression or the zone gives no time any more.
  NothingToStart
  NotWritten(storage.Failure)
}

/// Goes on from the first time after `now`. A single time that passed while it
/// was paused starts now. `tx` is the connection of its transaction.
pub fn handle(
  tx: pog.Connection,
  calendar: domain.Calendar(storage.Failure),
  person_id: String,
  id: String,
  now now: Int,
) -> Result(Nil, NotResumed) {
  use found <- result.try(
    case id {
      "" -> Ok([])
      _ -> manage.list(tx, person_id, id)
    }
    |> result.map_error(NotWritten),
  )
  case found {
    [] -> Error(Unknown)
    [manage.Stored(paused: False, ..), ..] -> Ok(Nil)
    [manage.Stored(plan:, next_at:, ..), ..] -> {
      use start <- result.try(case plan {
        domain.Event(..) -> Ok(None)
        // A single time that has run has nothing to go on with.
        domain.Once(_) ->
          Ok(
            option.map(next_at, fn(at) {
              let at = case at > now {
                True -> at
                False -> now
              }
              domain.Start(at:, wall: at)
            }),
          )
        domain.Cron(expression:, zone:) ->
          domain.following(calendar, expression, zone, now)
          |> result.map(Some)
          |> result.map_error(fn(unplanned) {
            case unplanned {
              domain.ClockFailed(failure) -> NotWritten(failure)
              domain.Refused(_) -> NothingToStart
            }
          })
      })
      manage.resume(tx, person_id, id, start)
      |> result.replace(Nil)
      |> result.map_error(NotWritten)
    }
  }
}
