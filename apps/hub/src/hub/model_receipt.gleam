//// A spare is a separate paid request, not a change of the conversation's
//// model. Read the route from the reservation, never from the engine.

import audit
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import hub/steps
import models

pub type Invalid {
  MissingRoute
  OtherModel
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

/// Drop just the disclosure line, keeping other notes and the answer.
pub fn for_context(text: String, name: String) -> String {
  case text {
    "Answered by " <> _ ->
      case string.split_once(text, "\n") {
        Ok(#(first, rest)) ->
          case first == line(name) {
            True ->
              case rest {
                "\n" <> answer -> answer
                _ -> rest
              }
            False -> text
          }
        Error(Nil) -> text
      }
    _ -> text
  }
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
