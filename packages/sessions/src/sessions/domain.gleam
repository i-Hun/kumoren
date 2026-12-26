//// Rules of a session and its turns. Pure: no database, clock, network, process.

import gleam/bool
import gleam/option.{type Option}
import gleam/string
import sessions/values

/// Characters of one user message.
pub const text_limit = 32_000

/// Characters of an answer, and of its private draft.
pub const answer_limit = 200_000

/// A user message that passed every rule. Only `message` can build one.
pub opaque type Message {
  Message(
    session_id: String,
    request_key: String,
    text: String,
    sandbox_name: String,
  )
}

/// The sandbox of a team session: each turn gets one of its own. It is no name
/// that a sandbox can have.
pub const per_turn_sandbox = ":turn"

/// The name of the sandbox of one turn, as `sessions.turn_sandbox` in SQL.
/// OpenShell takes no name longer than 19 characters.
pub fn turn_sandbox_name(turn_id: String) -> String {
  "t-" <> string.slice(turn_id, at_index: 0, length: 17)
}

/// How many turns of a person may work at once unless the installation says
/// otherwise: one on their disk, the others in sandboxes of their own.
pub const turns_per_person = 10

/// Why a value was refused before it reached the store.
pub type Invalid {
  InvalidSessionId
  InvalidRequestKey
  InvalidTurnId
  InvalidClaimKey
  InvalidCode
  /// Not a name that a sandbox can have.
  InvalidSandboxName
  /// The number of a claim is positive.
  InvalidClaimNumber
  /// A lease lasts from one second to one hour.
  InvalidLease
  /// A message sequence is a positive number.
  InvalidSequence
  EmptyText
  /// The answer is blank.
  EmptyAnswer
  /// The text holds the null character. PostgreSQL cannot store it.
  NullCharacter
  TextTooLong(limit: Int)
}

/// What the store holds for a request key after an append.
pub type Stored {
  Added(sequence: Int)
  AlreadyThere(sequence: Int, text: String)
}

/// The place of the message in its session.
pub type Receipt {
  /// The message is new.
  Accepted(sequence: Int)
  /// The same request came again. Nothing was written.
  Replayed(sequence: Int)
}

/// Checks every value and gives the first problem. The text is kept as it came.
pub fn message(
  session_id session_id: String,
  request_key request_key: String,
  text text: String,
  sandbox_name sandbox_name: String,
) -> Result(Message, Invalid) {
  use <- bool.guard(!values.is_id(session_id), Error(InvalidSessionId))
  use <- bool.guard(!values.is_id(request_key), Error(InvalidRequestKey))
  use <- bool.guard(string.trim(text) == "", Error(EmptyText))
  use <- bool.guard(string.contains(text, "\u{0000}"), Error(NullCharacter))
  use <- bool.guard(
    string.length(text) > text_limit,
    Error(TextTooLong(text_limit)),
  )
  use <- bool.guard(
    !values.is_sandbox_name(sandbox_name) && sandbox_name != per_turn_sandbox,
    Error(InvalidSandboxName),
  )
  Ok(Message(session_id:, request_key:, text:, sandbox_name:))
}

/// The checked id.
pub fn session_id(message: Message) -> String {
  message.session_id
}

/// What makes a repeat of the message known.
pub fn request_key(message: Message) -> String {
  message.request_key
}

/// The text as it came, with its spaces.
pub fn text(message: Message) -> String {
  message.text
}

/// A name that a sandbox can have, or `per_turn_sandbox`.
pub fn sandbox_name(message: Message) -> String {
  message.sandbox_name
}

/// The request key belongs to the message with this sequence and another text.
pub type KeyTaken {
  KeyTaken(sequence: Int)
}

/// A request key belongs to one text. The same key with another text is refused.
pub fn receipt(message: Message, stored: Stored) -> Result(Receipt, KeyTaken) {
  case stored {
    Added(sequence:) -> Ok(Accepted(sequence))
    AlreadyThere(sequence:, text:) if text == message.text ->
      Ok(Replayed(sequence))
    AlreadyThere(sequence:, ..) -> Error(KeyTaken(sequence))
  }
}

/// A checked request to open a turn. Only `open` can build one.
pub opaque type Open {
  Open(turn_id: String, session_id: String, message_sequence: Int)
}

/// Checks every value and gives the first problem. Whether the message exists,
/// the store says.
pub fn open(
  turn_id turn_id: String,
  session_id session_id: String,
  message_sequence message_sequence: Int,
) -> Result(Open, Invalid) {
  use <- bool.guard(!values.is_id(turn_id), Error(InvalidTurnId))
  use <- bool.guard(!values.is_id(session_id), Error(InvalidSessionId))
  use <- bool.guard(message_sequence < 1, Error(InvalidSequence))
  Ok(Open(turn_id:, session_id:, message_sequence:))
}

/// Turn id, session id and message sequence.
pub fn open_parts(request: Open) -> #(String, String, Int) {
  #(request.turn_id, request.session_id, request.message_sequence)
}

/// A checked request for work. Only `claim` can build one.
pub opaque type Claim {
  Claim(claim_key: String, lease_seconds: Int, sandboxes: Sandboxes)
}

/// Whether the installation runs the work of a session in a sandbox.
pub type Sandboxes {
  WithSandboxes
  WithoutSandboxes
}

/// Checks every value and gives the first problem.
pub fn claim(
  claim_key claim_key: String,
  lease_seconds lease_seconds: Int,
  sandboxes sandboxes: Sandboxes,
) -> Result(Claim, Invalid) {
  use <- bool.guard(!values.is_id(claim_key), Error(InvalidClaimKey))
  use <- bool.guard(!values.is_lease(lease_seconds), Error(InvalidLease))
  Ok(Claim(claim_key:, lease_seconds:, sandboxes:))
}

/// Claim key, lease in seconds and whether there are sandboxes.
pub fn claim_parts(request: Claim) -> #(String, Int, Sandboxes) {
  #(request.claim_key, request.lease_seconds, request.sandboxes)
}

/// A checked request to extend a lease. Only `renew` can build one.
pub opaque type Renew {
  Renew(turn_id: String, claim_number: Int, lease_seconds: Int)
}

/// Checks every value and gives the first problem. Whether the claim is live,
/// the store says.
pub fn renew(
  turn_id turn_id: String,
  claim_number claim_number: Int,
  lease_seconds lease_seconds: Int,
) -> Result(Renew, Invalid) {
  use <- bool.guard(!values.is_id(turn_id), Error(InvalidTurnId))
  use <- bool.guard(claim_number < 1, Error(InvalidClaimNumber))
  use <- bool.guard(!values.is_lease(lease_seconds), Error(InvalidLease))
  Ok(Renew(turn_id:, claim_number:, lease_seconds:))
}

/// Turn id, claim number and lease in seconds.
pub fn renew_parts(request: Renew) -> #(String, Int, Int) {
  #(request.turn_id, request.claim_number, request.lease_seconds)
}

/// A checked request to end a turn with an answer. Only `complete` can build
/// one.
pub opaque type Complete {
  Complete(
    turn_id: String,
    claim_number: Int,
    answer: String,
    private_draft: String,
  )
}

/// The answer must not be blank; the draft may be empty. Each may have
/// `answer_limit` characters.
pub fn complete(
  turn_id turn_id: String,
  claim_number claim_number: Int,
  answer answer: String,
  private_draft private_draft: String,
) -> Result(Complete, Invalid) {
  use <- bool.guard(!values.is_id(turn_id), Error(InvalidTurnId))
  use <- bool.guard(claim_number < 1, Error(InvalidClaimNumber))
  use <- bool.guard(string.trim(answer) == "", Error(EmptyAnswer))
  use <- bool.guard(string.contains(answer, "\u{0000}"), Error(NullCharacter))
  use <- bool.guard(
    string.length(answer) > answer_limit,
    Error(TextTooLong(answer_limit)),
  )
  use <- bool.guard(
    string.contains(private_draft, "\u{0000}"),
    Error(NullCharacter),
  )
  use <- bool.guard(
    string.length(private_draft) > answer_limit,
    Error(TextTooLong(answer_limit)),
  )
  Ok(Complete(turn_id:, claim_number:, answer:, private_draft:))
}

/// Turn id, claim number, answer and private draft.
pub fn complete_parts(request: Complete) -> #(String, Int, String, String) {
  #(
    request.turn_id,
    request.claim_number,
    request.answer,
    request.private_draft,
  )
}

/// A checked request to end a turn without an answer. Only `fail` can build
/// one.
pub opaque type Fail {
  Fail(turn_id: String, claim_number: Int, code: String)
}

/// `code` is 1 to 64 lower-case letters, digits and `_`, so no text of a model
/// or a person gets in.
pub fn fail(
  turn_id turn_id: String,
  claim_number claim_number: Int,
  code code: String,
) -> Result(Fail, Invalid) {
  use <- bool.guard(!values.is_id(turn_id), Error(InvalidTurnId))
  use <- bool.guard(claim_number < 1, Error(InvalidClaimNumber))
  use <- bool.guard(!values.is_code(code), Error(InvalidCode))
  Ok(Fail(turn_id:, claim_number:, code:))
}

/// Turn id, claim number and code.
pub fn fail_parts(request: Fail) -> #(String, Int, String) {
  #(request.turn_id, request.claim_number, request.code)
}

/// A checked wish of a person to stop a turn. Only `stop` can build one.
pub opaque type Stop {
  Stop(session_id: String, turn_id: String)
}

/// The session comes along, so that nobody stops a turn of another one by its
/// id.
pub fn stop(
  session_id session_id: String,
  turn_id turn_id: String,
) -> Result(Stop, Invalid) {
  use <- bool.guard(!values.is_id(session_id), Error(InvalidSessionId))
  use <- bool.guard(!values.is_id(turn_id), Error(InvalidTurnId))
  Ok(Stop(session_id:, turn_id:))
}

/// Session id and turn id.
pub fn stop_parts(request: Stop) -> #(String, String) {
  #(request.session_id, request.turn_id)
}

/// A checked word of an engine that it stopped. Only `confirm` can build one.
pub opaque type Confirm {
  Confirm(turn_id: String, claim_number: Int)
}

/// The claim need not be live any more, but it has to be the last one of the
/// turn.
pub fn confirm(
  turn_id turn_id: String,
  claim_number claim_number: Int,
) -> Result(Confirm, Invalid) {
  use <- bool.guard(!values.is_id(turn_id), Error(InvalidTurnId))
  use <- bool.guard(claim_number < 1, Error(InvalidClaimNumber))
  Ok(Confirm(turn_id:, claim_number:))
}

/// Turn id and claim number.
pub fn confirm_parts(request: Confirm) -> #(String, Int) {
  #(request.turn_id, request.claim_number)
}

/// A checked request to read a session. Only `read` can build one.
pub opaque type Read {
  Read(session_id: String)
}

/// Checks the id only. Who may read the session, the caller checks.
pub fn read(session_id session_id: String) -> Result(Read, Invalid) {
  use <- bool.guard(!values.is_id(session_id), Error(InvalidSessionId))
  Ok(Read(session_id:))
}

/// The checked id.
pub fn read_session_id(request: Read) -> String {
  request.session_id
}

/// The same id when it is valid.
pub fn read_turn(turn_id turn_id: String) -> Result(String, Invalid) {
  use <- bool.guard(!values.is_id(turn_id), Error(InvalidTurnId))
  Ok(turn_id)
}

/// What became of the request to open a turn.
pub type Opened {
  /// The turn is new.
  Opened(turn_id: String)
  /// The message already had a turn. Nothing was written.
  AlreadyOpen(turn_id: String)
  /// A prior message or an active turn has the slot.
  Queued
}

/// `claim_number` grows with every claim of the turn, so a late engine is
/// recognised.
pub type Claimed {
  Claimed(
    turn_id: String,
    session_id: String,
    question: String,
    claim_number: Int,
    /// Empty without a sandbox.
    sandbox_name: String,
  )
  NothingToClaim
}

/// `CompletedBefore` answers a repeat. With `SteeringPending` nothing was
/// written: a correction is unread.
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

/// What a stop did. A repeat gets the answer that is true now.
pub type StopOutcome {
  /// The wish is stored. The engine that holds the turn still has to stop.
  StopAsked
  /// The turn is stopped.
  StoppedNow
}

/// The turn is stopped. `StopConfirmedBefore` answers a repeat.
pub type StopConfirmed {
  StopConfirmed
  StopConfirmedBefore
}

/// What a turn is now. `answer` and `private_draft` exist only when done.
pub type State {
  Running
  /// Runs no engine until a person answers or the deadline passes.
  Waiting
  /// A person asked to stop, and an engine may still work on it.
  Stopping
  Stopped
  Done(answer: String, private_draft: String)
  Failed(code: String)
}

/// The turn that a message opened, as it is now.
pub type Turn {
  Turn(turn_id: String, state: State)
}

/// One message, including those withdrawn before they reached the agent.
pub type Entry {
  Entry(
    sequence: Int,
    text: String,
    turn: Option(Turn),
    correction: Option(Correction),
    waiting: Bool,
  )
}

/// A correction's receipt, or a withdrawal from either queue.
pub type Correction {
  AlreadyRead
  NotYetRead
  Cancelled
}

/// The read and the locked decision must agree about which messages can move.
pub fn waiting(
  delivery: String,
  started: Bool,
  recorded: Bool,
  offered: Bool,
) -> Bool {
  { delivery == "next" && !started }
  || { delivery == "current" && !recorded && !offered }
}

/// Why a decision under lock refused the request. It never carries the text.
pub type Refusal {
  UnknownMessage
  TurnIdReused
  ClaimFinished
  SandboxBusy
  UnknownTurn
  UnknownSession
  NotClaimed
  /// Another engine has the turn, or the lease of this claim ran out.
  ClaimLost
  TurnFinished
  /// A person stopped the turn: it is stopping or stopped.
  TurnStopped
  StopNotRequested
  /// The same claim key raced another claim. Repeat with the same key.
  Retry
}
