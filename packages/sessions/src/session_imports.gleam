//// The second public file of the sessions module, because `sessions` is full:
//// what another platform had in its conversations. The refusals of `sessions`
//// hold here too.

import gleam/result
import gleam/time/timestamp.{type Timestamp}
import pog
import sessions
import sessions/domain
import sessions/import_exchange/handler
import sessions/import_exchange/postgres
import storage

/// Writes a message with its answer as a turn that is done, once per `id`, all
/// of it or nothing. `id` names the message among all of an installation; `at`
/// is when the other platform got it. The same `id` with the same text is
/// `Replayed`, with another text `RequestKeyReused`. Nothing starts: no engine
/// gets such a turn.
pub fn exchange(
  db: pog.Connection,
  session_id session_id: String,
  id id: String,
  text text: String,
  answer answer: String,
  sandbox_name sandbox_name: String,
  at at: Timestamp,
) -> Result(sessions.Receipt, sessions.Refusal) {
  let command =
    handler.Command(session_id:, id:, text:, answer:, sandbox_name:, at:)
  handler.handle(write(db, _), command)
  |> result.map_error(fn(stop) {
    case stop {
      handler.Failed(refusal) -> refusal
      handler.Invalid(invalid) -> refused(invalid)
    }
  })
}

/// Whether somebody wrote into the session besides the imports.
pub fn written_here(
  db: pog.Connection,
  session_id session_id: String,
) -> Result(Bool, sessions.Refusal) {
  postgres.written_here(db, session_id) |> result.map_error(unstored)
}

fn write(
  db: pog.Connection,
  command: handler.Command,
) -> Result(sessions.Receipt, sessions.Refusal) {
  use tx <- storage.transaction(db, on_failure: unstored)
  let handler.Command(session_id:, id:, text:, sandbox_name:, ..) = command
  use receipt <- result.try(sessions.accept_message(
    sessions.in_transaction(tx, False).0,
    session_id:,
    request_key: handler.prefix <> id,
    text:,
    sandbox_name:,
  ))
  case receipt {
    sessions.Replayed(_) -> Ok(receipt)
    sessions.Accepted(sequence:) ->
      postgres.finish(tx, command, sequence)
      |> result.map_error(unstored)
      |> result.replace(receipt)
  }
}

/// `domain.complete` gives only the reasons about the answer and about ids.
fn refused(invalid: domain.Invalid) -> sessions.Refusal {
  case invalid {
    domain.EmptyAnswer -> sessions.EmptyAnswer
    domain.NullCharacter -> sessions.NullCharacter
    domain.TextTooLong(limit:) -> sessions.TextTooLong(limit)
    domain.InvalidSessionId -> sessions.InvalidSessionId
    domain.InvalidRequestKey -> sessions.InvalidRequestKey
    domain.InvalidTurnId -> sessions.InvalidTurnId
    domain.InvalidClaimKey -> sessions.InvalidClaimKey
    domain.InvalidCode -> sessions.InvalidCode
    domain.InvalidSandboxName -> sessions.InvalidSandboxName
    domain.InvalidClaimNumber -> sessions.InvalidClaimNumber
    domain.InvalidLease -> sessions.InvalidLease
    domain.InvalidSequence -> sessions.InvalidSequence
    domain.EmptyText -> sessions.EmptyText
  }
}

fn unstored(failure: storage.Failure) -> sessions.Refusal {
  case failure {
    storage.Unavailable -> sessions.TryAgain
    storage.Constraint(name:) -> sessions.StoreDefect(name)
    storage.Defect(detail:) -> sessions.StoreDefect(detail)
  }
}
