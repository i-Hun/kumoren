//// A message keeps its sequence, including after withdrawal. Only messages
//// which have not reached a turn or a steering poll may change places.

import gleam/bool
import gleam/list
import gleam/result
import gleam/set
import pog
import sessions/queue/postgres
import storage

pub type Refusal {
  InvalidQueue
  UnknownMessage
  MessageTaken
  MixedQueue
  StoreFailed(storage.Failure)
}

pub fn cancel(
  db: pog.Connection,
  session_id: String,
  sequence: Int,
) -> Result(Nil, Refusal) {
  use <- bool.guard(!valid(sequence), Error(InvalidQueue))
  use tx, rows <- selected(db, session_id, [sequence])
  case rows {
    [postgres.Message(delivery: "cancelled", ..)] -> Ok(Nil)
    [postgres.Message(waiting: True, ..)] ->
      postgres.cancel(tx, session_id, sequence) |> result.map_error(StoreFailed)
    [_] -> Error(MessageTaken)
    _ -> Error(UnknownMessage)
  }
}

pub fn reorder(
  db: pog.Connection,
  session_id: String,
  sequences: List(Int),
) -> Result(Nil, Refusal) {
  let count = list.length(sequences)
  use <- bool.guard(
    count < 2
      || !list.all(sequences, valid)
      || set.size(set.from_list(sequences)) != count,
    Error(InvalidQueue),
  )
  use tx, rows <- selected(db, session_id, sequences)
  case rows {
    [] -> Error(UnknownMessage)
    [first, ..rest] -> {
      use <- bool.guard(list.length(rows) != count, Error(UnknownMessage))
      use <- bool.guard(
        list.any(rows, fn(row) { !row.waiting }),
        Error(MessageTaken),
      )
      use <- bool.guard(
        list.any(rest, fn(row) { row.delivery != first.delivery }),
        Error(MixedQueue),
      )
      let slots = list.map(rows, fn(row) { row.slot })
      postgres.reorder(tx, session_id, sequences, slots)
      |> result.map_error(StoreFailed)
    }
  }
}

fn valid(sequence: Int) -> Bool {
  sequence > 0 && sequence <= 9_223_372_036_854_775_807
}

fn selected(
  db: pog.Connection,
  session: String,
  sequences: List(Int),
  change: fn(pog.Connection, List(postgres.Message)) -> Result(Nil, Refusal),
) -> Result(Nil, Refusal) {
  use tx <- storage.transaction(db, StoreFailed)
  use rows <- result.try(
    postgres.selected(tx, session, sequences) |> result.map_error(StoreFailed),
  )
  change(tx, rows)
}
