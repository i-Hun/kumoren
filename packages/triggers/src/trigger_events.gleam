//// Public entry for the events that another program sends to a trigger
//// (ADR-0094). `triggers` makes the triggers; this takes what starts them.

import gleam/result
import pog
import storage
import triggers/receive/handler as receiving
import triggers/receive/postgres as receive_postgres

/// An event that another program sent to a trigger.
pub type Event =
  receiving.Event

pub const incoming = receiving.Event

/// How many events of one trigger wait to be sent.
pub const waiting_limit = receiving.waiting_limit

pub type Received {
  Accepted
  /// Taken before.
  Repeated
  /// The trigger is narrowed to other events: no run.
  Ignored
}

pub type NotReceived {
  /// No such trigger, or its check did not pass.
  Unauthorized
  TriggerPaused
  /// The body is not text.
  NotText
  /// The trigger reads a field of the body, and the body is not JSON.
  NotJson
  /// `waiting_limit` of its events wait.
  Busy
  NotTaken(storage.Failure)
}

/// The secret that the program of a trigger shows. `master` is a secret of the
/// installation: the same one gives the same answer again.
pub fn secret(master: String, id: String) -> String {
  receiving.secret(master, id)
}

/// Takes an event and adds its run, once. `now` is in seconds since 1970.
pub fn receive(
  db: pog.Connection,
  master master: String,
  event event: Event,
  now now: Int,
) -> Result(Received, NotReceived) {
  receiving.handle(receive_postgres.store(db), master, event, now:)
  |> result.map(fn(received) {
    case received {
      receiving.Accepted -> Accepted
      receiving.Repeated -> Repeated
      receiving.Ignored -> Ignored
    }
  })
  |> result.map_error(fn(reason) {
    case reason {
      receiving.Unauthorized -> Unauthorized
      receiving.TriggerPaused -> TriggerPaused
      receiving.NotText -> NotText
      receiving.NotJson -> NotJson
      receiving.TooMany -> Busy
      receiving.NotStored(failure) -> NotTaken(failure)
    }
  })
}
