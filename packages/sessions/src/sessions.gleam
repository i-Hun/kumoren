//// Public entry of the sessions module. Other packages import only this file.

import gleam/list
import gleam/option.{type Option}
import gleam/result
import pog
import sessions/accept_message/handler
import sessions/accept_message/postgres as message_postgres
import sessions/adapters
import sessions/claim_turn/handler as claim_handler
import sessions/close_stopped/handler as close_handler
import sessions/complete_turn/handler as complete
import sessions/confirm_stop/handler as confirm
import sessions/conversation
import sessions/conversation_list/postgres as conversation_list
import sessions/domain
import sessions/fail_turn/handler as fail
import sessions/measure/postgres as measure_postgres
import sessions/open_turn/handler as open_handler
import sessions/ports
import sessions/read_session/handler as read_handler
import sessions/read_session/postgres as read_postgres
import sessions/refusal
import sessions/renew_claim/handler as renew
import sessions/renew_claim/postgres as renewal
import sessions/sandbox_operation/handler as sandbox_operation
import sessions/sandbox_operation/postgres as operations
import sessions/select_model/handler as selection
import sessions/select_model/postgres as models
import sessions/steering
import sessions/stop_turn/handler as stop_handler
import sessions/store
import storage

/// Where messages are accepted. Other packages only pass it on.
pub type MessageStore =
  ports.MessageStore

/// Where turns are kept. Other packages only pass it on.
pub type TurnStore =
  ports.TurnStore

/// The place of the message in its session. `Replayed` means that the same
/// request came before and nothing was written.
pub type Receipt {
  Accepted(sequence: Int)
  Replayed(sequence: Int)
}

/// What became of a message. A `Queued` one gets its turn by itself.
pub type Opened {
  Opened(turn_id: String)
  AlreadyOpen(turn_id: String)
  Queued
}

/// The turn that an engine got to work on. `claim_number` proves the claim in
/// every later call. `sandbox_name` is empty without a sandbox.
pub type Claim {
  Claimed(
    turn_id: String,
    session_id: String,
    question: String,
    claim_number: Int,
    sandbox_name: String,
  )
  NothingToClaim
}

/// `CompletedBefore` answers a repeat with the same texts. With `SteeringPending`
/// nothing was written: the turn has unread corrections and goes on.
pub type Completed {
  Completed
  CompletedBefore
  SteeringPending
}

/// `TurnFailedBefore` answers a repeat with the same code.
pub type Failed {
  TurnFailed
  TurnFailedBefore
}

/// `StopAsked`: an engine holds the turn and still has to confirm.
/// `StoppedNow`: the turn has ended.
pub type StopOutcome {
  StopAsked
  StoppedNow
}

/// `StopConfirmedBefore` answers a repeat.
pub type StopConfirmed {
  StopConfirmed
  StopConfirmedBefore
}

/// What a turn is now. `Waiting` needs a person or a deadline, and no engine
/// works on it. `private_draft` is for the owner of the session only.
pub type State {
  Running
  Waiting
  Stopping
  Stopped
  Done(answer: String, private_draft: String)
  Failed(code: String)
}

/// The turn of a message and what it is now.
pub type Turn {
  Turn(turn_id: String, state: State)
}

/// How a turn has ended.
pub type Ending {
  EndedDone
  EndedFailed
  EndedStopped
}

/// One message of a session. A message without a turn waits or is a correction;
/// only then `correction` is there and says whether the turn has taken it in.
pub type Entry {
  Entry(
    sequence: Int,
    text: String,
    turn: Option(Turn),
    /// `None` when the message was not meant for a running turn.
    correction: Option(Correction),
  )
}

/// A message for a running turn, and whether the turn has read it.
pub type Correction {
  Read
  Unread
}

/// Why nothing was done. After `TryAgain` the outcome may be unknown: repeat
/// with the same key. `StoreDefect` is for the log, not for a person.
pub type Refusal {
  InvalidSessionId
  InvalidRequestKey
  InvalidTurnId
  InvalidClaimKey
  InvalidCode
  InvalidSandboxName
  InvalidClaimNumber
  InvalidLease
  InvalidSequence
  EmptyText
  EmptyAnswer
  NullCharacter
  TextTooLong(limit: Int)
  RequestKeyReused
  ModelNotSelected
  OtherModel
  ModelUnavailable
  TurnIdReused
  UnknownMessage
  UnknownTurn
  UnknownSession
  NotClaimed
  /// Another engine has the turn, or the lease of this claim ran out.
  ClaimLost
  TurnFinished
  TurnStopped
  StopNotRequested
  ClaimFinished
  TryAgain
  StoreDefect(detail: String)
}

/// The message store. Each accepted message is a transaction of its own.
pub const postgres = message_postgres.store

/// The turn store. Each step is a transaction of its own.
pub const postgres_turns = adapters.turns

/// The same with another number of turns of one person that work at once.
pub const postgres_turns_limited = adapters.turns_limited

/// The number that `postgres_turns` takes.
pub const turns_per_person = domain.turns_per_person

/// The same, which also tells of every turn that it ends. `tell` runs in the
/// transaction of the end: what it writes is stored with it, or the turn stays.
pub fn postgres_turns_telling(
  db: pog.Connection,
  turns_per_person turns_per_person: Int,
  tell tell: fn(pog.Connection, String, String, Ending) ->
    Result(Nil, storage.Failure),
) -> TurnStore {
  use tx, session_id, turn_id, ending <- adapters.turns_telling(
    db,
    turns_per_person:,
  )
  let ending = case ending {
    store.EndedDone -> EndedDone
    store.EndedFailed -> EndedFailed
    store.EndedStopped -> EndedStopped
  }
  tell(tx, session_id, turn_id, ending)
}

/// Both stores in one transaction. The writer, not the key, identifies automation.
pub const in_transaction = adapters.inbox

/// Operations of sandboxes, and the sandboxes of one turn left to remove.
pub const sandbox_operations = operations.operations

/// Whether an operation may run, for the note about it.
pub type Admission =
  operations.Admission

/// The answer of an admission that lets the operation run.
pub const admitted = operations.Admitted

/// Whether the launcher has closed an operation it did not run.
pub type Withdrawal =
  operations.Withdrawal

/// Closed, also if it already was; or nothing matched.
pub const withdrawn = operations.Withdrawn

pub const withdrawal_refused = operations.WithdrawalRefused

/// Whether `admit` or `finish` changed the stored operations.
pub type OperationChange =
  sandbox_operation.Change

/// The two answers of `OperationChange`.
pub const operation_changed = sandbox_operation.Changed

pub const operation_unchanged = sandbox_operation.Unchanged

/// For `accept_message`: each turn of the session gets a sandbox of its own.
pub const per_turn_sandbox = domain.per_turn_sandbox

/// The list of conversations, their titles and their removal.
pub const conversations = conversation_list.conversations

/// Stores a message once per `request_key`. The same key with another text is
/// `RequestKeyReused`.
pub fn accept_message(
  store: MessageStore,
  session_id id: String,
  request_key key: String,
  text text: String,
  sandbox_name name: String,
) -> Result(Receipt, Refusal) {
  case handler.handle(store, handler.Command(id, key, text, name)) {
    Ok(domain.Accepted(sequence:)) -> Ok(Accepted(sequence))
    Ok(domain.Replayed(sequence:)) -> Ok(Replayed(sequence))
    Error(reason) -> Error(refused(reason))
  }
}

/// No choice yet for an older session or before the first message.
pub fn session_model(
  db: pog.Connection,
  session_id session_id: String,
) -> Result(Option(String), Refusal) {
  models.read(db, session_id) |> result.map_error(refused)
}

/// Set the model only if absent. Return the actual choice under the row lock.
pub fn bind_model(
  tx: pog.Connection,
  session_id session_id: String,
  model model: String,
) -> Result(String, Refusal) {
  models.bind(tx, session_id, model) |> result.map_error(refused)
}

/// Call after `accept_message` in its transaction. Only `Accepted(1)` is first.
/// `read` gives the stored or historically verified name under the same lock.
/// Roll back the message and its choice on refusal.
pub fn select_model(
  tx: pog.Connection,
  session_id session_id: String,
  first first: Bool,
  requested requested: Option(String),
  read read: fn() -> Result(Option(String), Refusal),
  available available: List(String),
) -> Result(Nil, Refusal) {
  use error <- result.map_error(selection.handle(
    bind_model(tx, session_id, _),
    first,
    requested,
    read,
    available,
  ))
  case error {
    selection.ModelNotSelected -> ModelNotSelected
    selection.OtherModel -> OtherModel
    selection.ModelUnavailable -> ModelUnavailable
    selection.StoreFailed(reason) -> reason
  }
}

/// Opens the turn of a message, at most one for it, or says that it waits.
pub fn open_turn(
  store: TurnStore,
  turn_id turn_id: String,
  session_id session_id: String,
  message_sequence message_sequence: Int,
) -> Result(Opened, Refusal) {
  let command = open_handler.Command(turn_id:, session_id:, message_sequence:)
  case open_handler.handle(store, command) {
    Ok(domain.Queued) -> Ok(Queued)
    Ok(domain.Opened(turn_id:)) -> Ok(Opened(turn_id))
    Ok(domain.AlreadyOpen(turn_id:)) -> Ok(AlreadyOpen(turn_id))
    Error(reason) -> Error(refused(reason))
  }
}

/// Whether the installation runs the work of a session in a sandbox.
pub type Sandboxes =
  domain.Sandboxes

/// The two values of `Sandboxes`.
pub const with_sandboxes = domain.WithSandboxes

pub const without_sandboxes = domain.WithoutSandboxes

/// A live key replays its claim, unless its turn has a sandbox and sandboxes were
/// switched off. A turn first claimed without a sandbox stays without one.
pub fn claim_turn(
  store: TurnStore,
  claim_key key: String,
  lease_seconds seconds: Int,
  sandboxes sandboxes: Sandboxes,
) -> Result(Claim, Refusal) {
  case
    claim_handler.handle(store, claim_handler.Command(key, seconds, sandboxes))
  {
    Ok(domain.Claimed(t, s, q, n, name)) -> Ok(Claimed(t, s, q, n, name))
    Ok(domain.NothingToClaim) -> Ok(NothingToClaim)
    Error(reason) -> Error(refused(reason))
  }
}

/// Extend a live lease, never shortening or reviving one. It may end a tenth of
/// `lease_seconds` earlier: a lease that was just moved is not written again.
pub fn renew_claim(
  store: TurnStore,
  turn_id turn_id: String,
  claim_number claim_number: Int,
  lease_seconds lease_seconds: Int,
) -> Result(Nil, Refusal) {
  renew.handle(store, renew.Command(turn_id:, claim_number:, lease_seconds:))
  |> result.map_error(refused)
}

/// Ends the lease of a live claim, so that any engine may take the turn over.
pub fn release_claim(
  db: pog.Connection,
  id: String,
  number: Int,
) -> Result(Nil, Refusal) {
  renewal.release(db, id, number) |> result.map_error(refused)
}

/// For `acknowledge`: whether the journal has the batch for the first time.
pub const first_write = steering.FirstWrite

pub const repeated_write = steering.RepeatedWrite

/// The answer of `acknowledge` when the messages are the ones in the inbox.
/// After any other, roll back.
pub const acknowledged = steering.Acknowledged

/// Lock a live claim in this transaction without extending its lease.
pub fn lock_claim(
  tx: pog.Connection,
  session_id: String,
  id: String,
  number: Int,
) -> Result(steering.Inbox, Refusal) {
  renewal.lock(tx, session_id, id, number, 0)
  |> result.map(fn(_) { steering.locked(tx, id) })
  |> result.map_error(renew.store_refusal)
  |> result.map_error(refused)
}

/// Ends the lease like a release. With a time the turn waits until then.
pub fn wait_claim(
  tx: pog.Connection,
  turn_id: String,
  claim_number: Int,
  until: Option(String),
) -> Result(Nil, Refusal) {
  renewal.wait(tx, turn_id, claim_number, until) |> result.map_error(refused)
}

/// Ends the wait of a running turn, in the transaction that stores the answer.
pub fn wake_turn(
  tx: pog.Connection,
  session_id: String,
  turn_id: String,
) -> Result(Nil, Refusal) {
  renewal.wake(tx, session_id, turn_id) |> result.map_error(refused)
}

/// Renew and lock until commit. Roll back on refusal.
pub fn hold_claim(
  tx: pog.Connection,
  session_id session_id: String,
  turn_id turn_id: String,
  claim_number claim_number: Int,
  lease_seconds lease_seconds: Int,
) -> Result(steering.Inbox, Refusal) {
  let store = adapters.turns_within(tx, session_id)
  use _ <- result.map(renew_claim(store, turn_id, claim_number, lease_seconds))
  steering.locked(tx, turn_id)
}

/// Ends the turn with its answer and opens the next one in the same
/// transaction. It needs a live claim.
pub fn complete_turn(
  store: TurnStore,
  turn_id turn_id: String,
  claim_number claim_number: Int,
  answer answer: String,
  private_draft private_draft: String,
) -> Result(Completed, Refusal) {
  let command = complete.Command(turn_id, claim_number, answer, private_draft)
  case complete.handle(store, command) {
    Ok(domain.Completed) -> Ok(Completed)
    Ok(domain.CompletedBefore) -> Ok(CompletedBefore)
    Ok(domain.SteeringPending) -> Ok(SteeringPending)
    Error(reason) -> Error(refused(reason))
  }
}

/// Ends the turn with a code. Unread corrections become the next message. It
/// needs a live claim.
pub fn fail_turn(
  store: TurnStore,
  turn_id turn_id: String,
  claim_number claim_number: Int,
  code code: String,
) -> Result(Failed, Refusal) {
  case fail.handle(store, fail.Command(turn_id:, claim_number:, code:)) {
    Ok(domain.TurnFailed) -> Ok(TurnFailed)
    Ok(domain.TurnFailedBefore) -> Ok(TurnFailedBefore)
    Error(reason) -> Error(refused(reason))
  }
}

/// A person stops a turn, also again; one ended otherwise is `TurnFinished`.
pub fn stop_turn(
  store: TurnStore,
  session_id session_id: String,
  turn_id turn_id: String,
) -> Result(StopOutcome, Refusal) {
  case stop_handler.handle(store, stop_handler.Command(session_id:, turn_id:)) {
    Ok(domain.StopAsked) -> Ok(StopAsked)
    Ok(domain.StoppedNow) -> Ok(StoppedNow)
    Error(reason) -> Error(refused(reason))
  }
}

/// The engine says that it stopped, also after its lease. The turn ends here.
pub fn confirm_stop(
  store: TurnStore,
  turn_id turn_id: String,
  claim_number claim_number: Int,
) -> Result(StopConfirmed, Refusal) {
  case confirm.handle(store, confirm.Command(turn_id:, claim_number:)) {
    Ok(domain.StopConfirmed) -> Ok(StopConfirmed)
    Ok(domain.StopConfirmedBefore) -> Ok(StopConfirmedBefore)
    Error(reason) -> Error(refused(reason))
  }
}

/// Close one stopped turn with a silent engine. Repeat until none remain.
pub fn close_stopped(store: TurnStore) -> Result(Option(String), Refusal) {
  close_handler.handle(store) |> result.map_error(refused)
}

/// What the session achieved before this turn: a summary of the oldest exchanges
/// and the later ones in full. Only turns that ended with an answer count.
pub const prior_exchanges = conversation.read

/// The summary that was saved under this key, with the last message sequence
/// that it covers.
pub const find_summary = conversation.find

/// Call it under the locks of `hold_claim`. A repeat with the same key and text
/// writes nothing; `InvalidSequence` means that the cut would lose something.
pub fn save_summary(
  tx: pog.Connection,
  turn_id: String,
  key: String,
  through: Int,
  text: String,
) -> Result(Nil, Refusal) {
  case conversation.save(tx, turn_id, key, through, text) {
    Ok(conversation.Saved) -> Ok(Nil)
    Ok(conversation.KeyReused) -> Error(RequestKeyReused)
    Ok(conversation.UnsafeCut) -> Error(InvalidSequence)
    Error(storage.Unavailable) -> Error(TryAgain)
    Error(storage.Constraint(name)) -> Error(StoreDefect(name))
    Error(storage.Defect(detail)) -> Error(StoreDefect(detail))
  }
}

/// For the operator: the turns of all sessions and whether the database answers.
pub type Load =
  measure_postgres.Load

pub const measures = measure_postgres.reads

/// Only the session owner may see the private draft in `Done`.
pub fn read_session(
  store: TurnStore,
  session_id session_id: String,
) -> Result(List(Entry), Refusal) {
  read_handler.handle(store, read_handler.Command(session_id:))
  |> result.map(list.map(_, domain_entry_to_public))
  |> result.map_error(refused)
}

/// What the turn is now, without a lock: it may change before the caller acts.
pub fn read_turn(
  db: pog.Connection,
  turn_id turn_id: String,
) -> Result(State, Refusal) {
  read_handler.turn(read_postgres.turn(db, _), turn_id)
  |> result.map(domain_state_to_public)
  |> result.map_error(refused)
}

fn domain_entry_to_public(row: domain.Entry) -> Entry {
  let turn =
    option.map(row.turn, fn(t) {
      Turn(t.turn_id, domain_state_to_public(t.state))
    })
  let correction =
    option.map(row.correction, fn(correction) {
      case correction {
        domain.AlreadyRead -> Read
        domain.NotYetRead -> Unread
      }
    })
  Entry(row.sequence, row.text, turn, correction)
}

fn domain_state_to_public(state: domain.State) -> State {
  case state {
    domain.Running -> Running
    domain.Waiting -> Waiting
    domain.Stopping -> Stopping
    domain.Stopped -> Stopped
    domain.Done(answer:, private_draft:) -> Done(answer:, private_draft:)
    domain.Failed(code:) -> Failed(code:)
  }
}

fn refused(reason: refusal.Refusal) -> Refusal {
  case reason {
    refusal.Rejected(invalid) -> rejected(invalid)
    refusal.RequestKeyReused -> RequestKeyReused
    refusal.UnknownMessage -> UnknownMessage
    refusal.TurnIdReused -> TurnIdReused
    refusal.UnknownTurn -> UnknownTurn
    refusal.UnknownSession -> UnknownSession
    refusal.NotClaimed -> NotClaimed
    refusal.ClaimLost -> ClaimLost
    refusal.ClaimFinished -> ClaimFinished
    refusal.TurnFinished -> TurnFinished
    refusal.TurnStopped -> TurnStopped
    refusal.StopNotRequested -> StopNotRequested
    refusal.TryAgain -> TryAgain
    refusal.StoreDefect(detail:) -> StoreDefect(detail)
  }
}

fn rejected(invalid: domain.Invalid) -> Refusal {
  case invalid {
    domain.InvalidSessionId -> InvalidSessionId
    domain.InvalidRequestKey -> InvalidRequestKey
    domain.InvalidTurnId -> InvalidTurnId
    domain.InvalidClaimKey -> InvalidClaimKey
    domain.InvalidCode -> InvalidCode
    domain.InvalidSandboxName -> InvalidSandboxName
    domain.InvalidClaimNumber -> InvalidClaimNumber
    domain.InvalidLease -> InvalidLease
    domain.InvalidSequence -> InvalidSequence
    domain.EmptyText -> EmptyText
    domain.EmptyAnswer -> EmptyAnswer
    domain.NullCharacter -> NullCharacter
    domain.TextTooLong(limit:) -> TextTooLong(limit)
  }
}

/// The corrections of a claimed turn, valid until its transaction ends.
pub type Inbox =
  steering.Inbox
