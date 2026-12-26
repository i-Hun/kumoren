//// Stores a message of a person and opens its turn, in one transaction.

import gleam/bit_array
import gleam/bool
import gleam/crypto
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/stored_model
import hub/wiki_extract
import pog
import sessions
import storage
import wiki_collection

pub type Selection {
  /// Internal automation and installations with just one configured model.
  Operator
  Interactive(requested: Option(String))
  /// Use the conversation's model. Never open a new conversation.
  Existing
}

/// Original user input, before file names are appended to the inbox body.
pub type Private {
  Private(person: String, name: String, text: String)
}

pub type Choice {
  Choice(
    model: Selection,
    agent: Option(fn(pog.Connection) -> Result(Nil, sessions.Refusal)),
    origin: Option(Private),
  )
}

/// Commit the choice, receipt and scheduling together. A correction already
/// has a target. A replay checks the model but never selects another agent.
pub fn accept(
  db: pog.Connection,
  operator: String,
  available: List(String),
  session_id: String,
  request_key: String,
  text: String,
  sandbox_name: String,
  choice: Choice,
) -> Result(sessions.Receipt, sessions.Refusal) {
  let unavailable = fn(failure) {
    case failure {
      storage.Unavailable -> sessions.TryAgain
      storage.Constraint(name) -> sessions.StoreDefect(name)
      storage.Defect(detail) -> sessions.StoreDefect(detail)
    }
  }
  use tx <- storage.transaction(db, unavailable)
  let #(messages, turns) = sessions.in_transaction(tx)
  use receipt <- result.try(sessions.accept_message(
    messages,
    session_id:,
    request_key:,
    text:,
    sandbox_name:,
  ))
  let first = receipt == sessions.Accepted(1)
  // Acceptance locks or creates the session. Roll back a creation if erasure
  // won the race, without a separate read before the inbox transaction.
  use <- bool.guard(
    first && choice.model == Existing,
    Error(sessions.UnknownSession),
  )
  let requested = case choice.model, first, available {
    Existing, _, _ -> None
    Operator, True, _ -> Some(operator)
    Operator, False, _ -> None
    Interactive(None), True, [only] -> Some(only)
    Interactive(requested), _, _ -> requested
  }
  use _ <- result.try(sessions.select_model(
    tx,
    session_id:,
    first:,
    requested:,
    read: fn() { stored_model.read(tx, session_id) },
    available:,
  ))
  use _ <- result.try(case receipt, choice.agent {
    sessions.Accepted(..), Some(choose) -> choose(tx)
    sessions.Replayed(..), _ | sessions.Accepted(..), None -> Ok(Nil)
  })
  use Nil <- result.try(case receipt, choice.origin {
    sessions.Accepted(sequence:), Some(origin) ->
      case wiki_extract.safe(origin.text) {
        True ->
          wiki_collection.message(
            tx,
            origin.person,
            session_id,
            origin.name,
            sequence,
            origin.text,
          )
          |> result.map_error(unavailable)
        False -> Ok(Nil)
      }
    sessions.Replayed(..), _ | sessions.Accepted(..), None -> Ok(Nil)
  })
  sessions.open_turn(
    turns,
    turn_id: new_turn_id(),
    session_id:,
    message_sequence: receipt.sequence,
  )
  |> result.replace(receipt)
}

fn new_turn_id() -> String {
  crypto.strong_random_bytes(16)
  |> bit_array.base16_encode
  |> string.lowercase
}
