//// The PostgreSQL adapters of all slices of a turn, as one store.

import pog
import sessions/accept_message/postgres as message
import sessions/claim_turn/postgres as claim
import sessions/close_stopped/postgres as close
import sessions/complete_turn/postgres as complete
import sessions/confirm_stop/postgres as confirm
import sessions/domain
import sessions/end_unfinished/postgres as end_unfinished
import sessions/fail_turn/postgres as fail
import sessions/open_turn/postgres as open
import sessions/ports
import sessions/read_session/postgres as read
import sessions/renew_claim/postgres as renew
import sessions/stop_turn/postgres as stop
import sessions/store

/// Every step runs in a transaction of its own.
pub fn turns(db: pog.Connection) -> ports.TurnStore {
  turns_limited(db, turns_per_person: domain.turns_per_person)
}

pub fn turns_limited(
  db: pog.Connection,
  turns_per_person turns_per_person: Int,
) -> ports.TurnStore {
  turns_telling(db, turns_per_person:, tell: store.tell_nobody)
}

/// The same, and `tell` hears of every turn that ends.
pub fn turns_telling(
  db: pog.Connection,
  turns_per_person turns_per_person: Int,
  tell tell: store.Tell,
) -> ports.TurnStore {
  ports.TurnStore(
    open: open.adapter(db),
    claim: claim.adapter(db, turns_per_person:),
    renew: renew.adapter(db),
    complete: complete.adapter(db, tell),
    fail: fail.adapter(db, tell),
    read: read.adapter(db),
    stop: stop.adapter(db, tell),
    confirm_stop: confirm.adapter(db, tell),
    close_stopped: close.adapter(db, tell),
    end_unfinished: fn() { end_unfinished.end_all(db) },
  )
}

/// Acceptance and opening share one commit, including a replay after a lost response.
pub fn inbox(
  tx: pog.Connection,
  automated: Bool,
) -> #(ports.MessageStore, ports.TurnStore) {
  #(
    ports.MessageStore(append: message.append(tx, _, automated:)),
    ports.TurnStore(..turns(tx), open: open.within(tx, _)),
  )
}

/// The same store, but a renewal belongs to the open transaction of the caller,
/// who knows the session.
pub fn turns_within(tx: pog.Connection, session_id: String) -> ports.TurnStore {
  ports.TurnStore(..turns(tx), renew: renew.renew_within(tx, session_id, _))
}
