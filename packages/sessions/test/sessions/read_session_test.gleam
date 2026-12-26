//// Behaviour of the read slice with a fake store. No database needed.

import gleam/option.{None, Some}
import sessions/domain
import sessions/fake
import sessions/ports
import sessions/read_session/handler
import sessions/refusal

fn store(
  read: fn(domain.Read) -> Result(List(domain.Entry), ports.StoreError),
) -> ports.TurnStore {
  ports.TurnStore(..fake.turns(), read:)
}

fn unreachable() -> ports.TurnStore {
  store(fn(_) { Error(ports.StoreDefect("the store must not be called")) })
}

pub fn entries_come_back_in_order_test() -> Nil {
  let entries = [
    domain.Entry(
      sequence: 1,
      text: "one",
      turn: None,
      correction: None,
      waiting: True,
    ),
    domain.Entry(
      sequence: 2,
      text: "two",
      turn: Some(domain.Turn("t-2", domain.Running)),
      correction: None,
      waiting: False,
    ),
  ]
  let seen = fn(request) {
    let assert "s-1" = domain.read_session_id(request)
    Ok(entries)
  }
  assert handler.handle(store(seen), handler.Command(session_id: "s-1"))
    == Ok(entries)
}

pub fn unknown_session_is_refused_test() -> Nil {
  let missing = fn(_) { Error(ports.StoreRefused(domain.UnknownSession)) }
  assert handler.handle(store(missing), handler.Command(session_id: "s-1"))
    == Error(refusal.UnknownSession)
}

pub fn store_errors_stay_typed_test() -> Nil {
  let unavailable = fn(_) { Error(ports.StoreUnavailable) }
  assert handler.handle(store(unavailable), handler.Command(session_id: "s-1"))
    == Error(refusal.TryAgain)
  let defect = fn(_) { Error(ports.StoreDefect("x")) }
  assert handler.handle(store(defect), handler.Command(session_id: "s-1"))
    == Error(refusal.StoreDefect("x"))
}

pub fn invalid_input_never_reaches_the_store_test() -> Nil {
  let refused = fn(session_id) {
    let assert Error(refusal.Rejected(invalid)) =
      handler.handle(unreachable(), handler.Command(session_id:))
    invalid
  }
  assert refused("") == domain.InvalidSessionId
  assert refused("a b") == domain.InvalidSessionId
}
