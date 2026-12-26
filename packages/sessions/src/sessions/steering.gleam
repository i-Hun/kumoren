//// Bound to the transaction and turn of a live claim. A journal replay can
//// only repeat its original receipt; a new write consumes an ordered prefix.

import gleam/list
import gleam/result
import pog
import sessions/sql
import storage

/// Sequence and text of each message, in their order.
pub type Corrections =
  List(#(Int, String))

/// Whether the journal has this batch for the first time.
pub type JournalWrite {
  FirstWrite
  RepeatedWrite
}

/// Whether the messages of a batch are the ones in the inbox.
pub type Acknowledgement {
  Acknowledged
  /// They are not: roll back.
  Mismatched
}

/// `acknowledge` gets the key of the journal entry, the messages in it and
/// whether it is a repeat.
pub type Inbox {
  Inbox(
    pending: fn() -> Result(Corrections, storage.Failure),
    /// Protect the pending batch only when the poll actually returns it.
    offer: fn() -> Result(Nil, storage.Failure),
    acknowledge: fn(String, Corrections, JournalWrite) ->
      Result(Acknowledgement, storage.Failure),
  )
}

/// The caller holds the lock of the turn until its transaction ends.
pub fn locked(tx: pog.Connection, turn_id: String) -> Inbox {
  Inbox(
    pending: fn() {
      use rows <- result.map(
        sql.pending_corrections(tx, turn_id)
        |> result.map_error(storage.failure),
      )
      list.map(rows.rows, fn(row) { #(row.sequence, row.body) })
    },
    offer: fn() {
      sql.offer_corrections(tx, turn_id)
      |> result.map_error(storage.failure)
      |> result.replace(Nil)
    },
    acknowledge: fn(key, messages, write) {
      case write, list.last(messages) {
        RepeatedWrite, _ -> {
          use rows <- result.map(
            sql.recorded_corrections(tx, turn_id, key)
            |> result.map_error(storage.failure),
          )
          list.map(rows.rows, fn(row) { #(row.sequence, row.body) })
          |> compared(messages)
        }
        FirstWrite, Error(Nil) -> Ok(Acknowledged)
        FirstWrite, Ok(#(through, _)) -> {
          use rows <- result.map(
            sql.acknowledge_corrections(tx, turn_id, key, through)
            |> result.map_error(storage.failure),
          )
          list.map(rows.rows, fn(row) { #(row.sequence, row.body) })
          |> compared(messages)
        }
      }
    },
  )
}

fn compared(stored: Corrections, given: Corrections) -> Acknowledgement {
  case stored == given {
    True -> Acknowledged
    False -> Mismatched
  }
}
