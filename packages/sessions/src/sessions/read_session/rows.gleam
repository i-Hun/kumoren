//// Turns of a message row in the read slice. Pure.

import gleam/option.{type Option, None, Some}
import gleam/result
import sessions/domain
import sessions/stored_state

/// The turn of a read row, or the defect of an impossible row.
pub type TurnRow {
  TurnRow(
    turn_id: String,
    state: String,
    stop: stored_state.Stop,
    claim_key: Option(String),
    failure_code: Option(String),
    answer: Option(String),
    private_draft: Option(String),
  )
}

/// The entry without `correction`, which the adapter fills in. The row is
/// refused when its columns contradict each other.
pub fn entry(
  sequence: Int,
  text: String,
  row: Option(TurnRow),
) -> Result(domain.Entry, stored_state.Defect) {
  case row {
    None ->
      Ok(domain.Entry(
        sequence:,
        text:,
        turn: None,
        correction: None,
        waiting: True,
      ))
    Some(row) -> {
      use state <- result.try(stored_state.read(
        row.state,
        row.stop,
        row.failure_code,
        row.answer,
        row.private_draft,
      ))
      Ok(domain.Entry(
        sequence:,
        text:,
        turn: Some(domain.Turn(row.turn_id, state)),
        correction: None,
        waiting: False,
      ))
    }
  }
}
