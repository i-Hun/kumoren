//// A spare is a separate paid request, not a change of the conversation's
//// model. Read the route from the reservation, never from the engine.

import audit
import delegation
import gleam/dict
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/steps
import models
import pog
import storage

pub type Invalid {
  MissingRoute
  OtherModel
}

/// An executor's first turn spends on the lead. Its own journal has no
/// sends. Resolve that journal only when needed, even after the split closes.
pub fn journal(
  db: pog.Connection,
  turn: String,
) -> Result(List(audit.Recorded), storage.Failure) {
  use events <- result.try(audit.events(db, turn))
  case events {
    [first, ..] if first.event.kind == "turn.opened" ->
      case
        dict.get(first.event.facts, "message_sequence"),
        steps.code(first.event, "session_id")
      {
        Ok(audit.Number(1)), Some(session) ->
          case list.any(events, fn(row) { row.event.kind == "usage.sent" }) {
            True -> Ok(events)
            False -> {
              use split <- result.try(delegation.of_part(db, session))
              case split {
                None -> Ok(events)
                Some(split) -> audit.events(db, split.lead_turn_id)
              }
            }
          }
        Ok(audit.Number(_)), _ | Ok(audit.Code(_)), _ | Error(Nil), _ ->
          Ok(events)
      }
    _ -> Ok(events)
  }
}

/// Keep malformed sends for replay to reject. A request owned by another
/// turn, even if charged here, must not advance this turn's loop.
pub fn sends(
  events: List(audit.Recorded),
  turn: String,
) -> List(audit.Recorded) {
  list.filter(events, fn(row) {
    row.event.kind == "usage.sent"
    && case steps.code(row.event, "request_id") {
      None -> True
      Some(id) ->
        case string.split_once(id, "/") {
          Ok(#(owner, _)) -> owner == turn
          Error(Nil) -> True
        }
    }
  })
}

fn route(events: List(audit.Recorded), id: String) -> Option(String) {
  use row <- option.then(
    list.find(events, fn(row) {
      row.event.kind == "usage.reserved"
      && steps.code(row.event, "request_id") == Some(id)
    })
    |> option.from_result,
  )
  steps.code(row.event, "route")
}

/// Only the final model request of this turn can name its answer. Ignore
/// summaries, the judge and requests billed to this turn by split executors.
pub fn note(
  events: List(audit.Recorded),
  turn: String,
) -> Result(List(String), Invalid) {
  let last =
    list.fold(events, None, fn(previous, row) {
      case row.event.kind {
        "usage.sent" ->
          case steps.code(row.event, "request_id") {
            Some(id) ->
              case string.split(id, "/") {
                [owner, "summary-" <> _, ..] if owner == turn -> previous
                [owner, _, "spare"] if owner == turn -> Some(id)
                [owner, _, ..] if owner == turn -> None
                _ -> previous
              }
            None -> previous
          }
        _ -> previous
      }
    })
  case last {
    None -> Ok([])
    Some(id) -> {
      // A completed turn has passed the hub's model check. Its reservation
      // names the answer even if missing token counts left the charge held.
      case route(events, id) {
        Some(name) -> Ok([line(name)])
        None -> Error(MissingRoute)
      }
    }
  }
}

fn line(name: String) -> String {
  "Answered by " <> name <> " (spare model)."
}

/// Bind both sides of the switch before matching the logical request to
/// the primary named in the opening of the journal.
pub fn primary(
  events: List(audit.Recorded),
  base: String,
  saved_route: String,
  actual: String,
) -> Result(String, Invalid) {
  case route(events, base), route(events, models.spare_id(base)) {
    Some(primary), Some(expected)
      if primary != expected && expected == saved_route && expected == actual
    -> Ok(primary)
    _, _ -> Error(OtherModel)
  }
}
