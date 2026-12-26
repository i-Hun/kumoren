//// The working copy of the successful exchanges before a turn. The owning
//// session and the upper bound both come from the turn, never the engine.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import pog
import sessions/domain
import sessions/refusal.{type Refusal}
import sessions/sql
import storage

/// An exchange is the sequence of its message, the question with its
/// corrections, and the answer.
pub type Conversation {
  Conversation(
    summary: Option(String),
    /// The questions and corrections of the exchanges that the summary covers.
    said: List(String),
    exchanges: List(#(Int, List(String), String)),
  )
}

/// Where a turn stands, and how far the summary that it sees goes.
type Place {
  Place(
    session_id: String,
    message_sequence: Int,
    through: Int,
    summary: Option(String),
  )
}

fn latest(
  db: pog.Connection,
  turn_id: String,
) -> Result(Option(Place), storage.Failure) {
  use rows <- result.map(
    sql.latest_summary(db, turn_id) |> result.map_error(storage.failure),
  )
  case rows.rows {
    [row, ..] ->
      Some(Place(
        session_id: row.session_id,
        message_sequence: row.message_sequence,
        through: option.unwrap(row.through_sequence, 0),
        summary: row.body,
      ))
    [] -> None
  }
}

/// The newest summary before this turn and the exchanges that it does not
/// cover.
pub fn read(
  db: pog.Connection,
  turn_id: String,
) -> Result(Conversation, storage.Failure) {
  use place <- result.try(latest(db, turn_id))
  case place {
    None -> Ok(Conversation(None, [], []))
    // No message lies before the turn.
    Some(Place(message_sequence:, summary:, ..)) if message_sequence <= 1 ->
      Ok(Conversation(summary, [], []))
    Some(Place(session_id:, message_sequence:, through:, summary:)) -> {
      use rows <- result.map(
        sql.list_exchanges(db, session_id, through, message_sequence)
        |> result.map_error(storage.failure),
      )
      let #(covered, open) =
        list.split_while(rows.rows, fn(row) { row.sequence <= through })
      Conversation(
        summary,
        list.flat_map(covered, fn(row) { [row.question, ..row.corrections] }),
        list.map(open, fn(row) {
          #(row.sequence, [row.question, ..row.corrections], row.answer)
        }),
      )
    }
  }
}

/// The done turn of the session that ran before this one.
pub fn previous_turn(
  db: pog.Connection,
  turn_id: String,
) -> Result(Option(String), storage.Failure) {
  use found <- result.map(
    sql.previous_turn(db, turn_id) |> result.map_error(storage.failure),
  )
  case found.rows {
    [row, ..] -> Some(row.turn_id)
    [] -> None
  }
}

/// The summary saved under this key and the last message sequence that it
/// covers.
pub fn find(
  tx: pog.Connection,
  turn_id: String,
  key: String,
) -> Result(Option(#(Int, String)), storage.Failure) {
  use found <- result.map(
    sql.find_summary(tx, turn_id, key) |> result.map_error(storage.failure),
  )
  case found.rows {
    [row, ..] -> Some(#(row.through_sequence, row.body))
    [] -> None
  }
}

fn failed(failure: storage.Failure) -> Refusal {
  case failure {
    storage.Unavailable -> refusal.TryAgain
    storage.Constraint(name) -> refusal.StoreDefect(name)
    storage.Defect(detail) -> refusal.StoreDefect(detail)
  }
}

/// Called under the session and turn locks in the claim transaction. Check
/// replay before progress, even if a later round has advanced the cut.
pub fn save(
  tx: pog.Connection,
  turn_id: String,
  key: String,
  through: Int,
  text: String,
) -> Result(Nil, Refusal) {
  use found <- result.try(find(tx, turn_id, key) |> result.map_error(failed))
  case found {
    Some(#(cut, body)) if cut == through && body == text -> Ok(Nil)
    Some(_) -> Error(refusal.RequestKeyReused)
    None -> {
      use place <- result.try(latest(tx, turn_id) |> result.map_error(failed))
      let covered = case place {
        Some(place) -> place.through
        None -> 0
      }
      case through <= covered {
        True -> Error(refusal.Rejected(domain.InvalidSequence))
        False -> {
          use saved <- result.try(
            sql.save_summary(tx, turn_id, key, through, text)
            |> result.map_error(storage.failure)
            |> result.map_error(failed),
          )
          case saved.rows {
            [] -> Error(refusal.Rejected(domain.InvalidSequence))
            [_, ..] -> Ok(Nil)
          }
        }
      }
    }
  }
}
