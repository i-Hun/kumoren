//// The second public file of the models module, because `models` is full: the
//// erasure of saved answers (ADR-0103).

import gleam/result
import models/erase/sql
import models/ports
import models/save_answer/postgres
import pog
import storage

/// A background call can outlive its source. Share the source lock with the
/// writer of the receipt, never with the provider. A removed source has no
/// replay to save; the live answer still settles its reservation.
pub fn while_present(
  db: pog.Connection,
  answers: ports.Answers,
  present: fn(pog.Connection) -> Result(Bool, storage.Failure),
) -> ports.Answers {
  let failure = fn(reason) {
    case reason {
      storage.Unavailable -> ports.AnswersUnavailable
      storage.Constraint(_) | storage.Defect(_) ->
        ports.AnswersFailed("could not lock the source of an answer")
    }
  }
  ports.Answers(..answers, save: fn(id, answer) {
    use tx <- storage.transaction(db, on_failure: failure)
    use exists <- result.try(present(tx) |> result.map_error(failure))
    case exists {
      True -> postgres.save(tx, id, answer)
      False -> Ok(Nil)
    }
  })
}

/// Deletes the saved answers of these requests. A request that is repeated
/// after that is refused by its turn, which is gone.
pub fn erase(
  tx: pog.Connection,
  request_ids: List(String),
) -> Result(Nil, storage.Failure) {
  sql.erase_answers(tx, request_ids)
  |> result.replace(Nil)
  |> result.map_error(storage.failure)
}
