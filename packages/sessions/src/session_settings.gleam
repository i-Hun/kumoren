//// Change the settings of a conversation between turns. The caller owns
//// the transaction so a written agent and a model can change together.

import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import pog
import sessions/settings/sql
import sessions/sql as shared
import storage

pub type Refusal {
  UnknownSession
  TurnRunning
  ModelUnavailable
  Failed(storage.Failure)
}

/// Hold the session lock until the caller has finished changing settings,
/// even when only the agent changes. Roll back on any refusal.
pub fn change(
  tx: pog.Connection,
  session_id: String,
  model: Option(String),
  available: List(String),
) -> Result(Nil, Refusal) {
  use locked <- result.try(query(shared.lock_session(tx, session_id)))
  use <- bool.guard(locked.count == 0, Error(UnknownSession))
  use turns <- result.try(query(sql.running_turn(tx, session_id)))
  case turns.rows, model {
    [], _ -> Error(UnknownSession)
    [row, ..], _ if row.running -> Error(TurnRunning)
    _, None -> Ok(Nil)
    _, Some(name) -> {
      use <- bool.guard(
        !list.contains(available, name),
        Error(ModelUnavailable),
      )
      query(sql.change_model(tx, session_id, name)) |> result.replace(Nil)
    }
  }
}

fn query(result: Result(a, pog.QueryError)) -> Result(a, Refusal) {
  result.map_error(result, fn(error) { Failed(storage.failure(error)) })
}
