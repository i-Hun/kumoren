//// What this module needs from the outside. Tests pass a fake, the application
//// passes an adapter.

import gleam/option.{type Option}
import mcp_calls/value.{type Value}

/// Sends headers and a body once: no retry, no redirect. The body of the reply, or
/// an error when none came.
pub type Gateway =
  fn(List(#(String, String)), String) -> Result(String, GatewayError)

/// Why there is no reply.
pub type GatewayError {
  /// None came, or not in time. The call may have been sent.
  NoReply
  ReplyNotText
  /// The status 401, 403 or 429 in place of a reply.
  TurnedAway(status: Int)
}

/// The status, the headers with small letters and the body.
pub type Answer =
  #(Int, List(#(String, String)), String)

/// Why a server itself gave no answer.
pub type AskFailure {
  TimedOut
  CertificateRefused
  Unreachable
  NotHttp
  AnswerNotText
}

/// Like `Gateway`, for a server itself.
pub type Ask =
  fn(List(#(String, String)), String) -> Result(Answer, AskFailure)

/// Why a record could not be read or written.
pub type StoreError {
  /// Not stored, or unknown.
  StoreUnavailable
  StoreDefect(detail: String)
}

/// The record of a call that was started before.
pub type Record {
  Record(digest: String, result: Option(String))
}

/// Whether a call was written down now.
pub type Started {
  StartedNow
  /// It was started before, or the limit does not allow it.
  NotStarted
}

/// Whether the gateway may send a call.
pub type Passage {
  /// This once.
  LetThrough
  HeldBack
}

/// Whether a call was closed without being sent.
pub type Closing {
  Closed
  /// The call was let through before, has a result or was never started.
  NotClosed
}

/// A call to write down.
pub type Start {
  Start(
    turn_id: String,
    call_id: String,
    digest: String,
    /// `None` when its answer must not count as something that the server showed.
    session_id: Option(String),
    /// `server/tool`.
    tool: String,
    /// The one that the call opens.
    address: Option(String),
    /// How many calls of this tool the turn may make.
    limit: Option(Int),
  )
}

/// What a tool answered, and the address that it opened.
pub type Shown {
  Shown(address: Option(String), text: String)
}

/// The records of calls that need no yes. The first texts are the turn and the
/// call.
pub type Records {
  Records(
    /// Writes down a new call that the limit allows.
    start: fn(Start) -> Result(Started, StoreError),
    find: fn(String, String) -> Result(Option(Record), StoreError),
    /// Whether the gateway may send this call now. The third text is its digest.
    allow: fn(String, String, String) -> Result(Passage, StoreError),
    /// Stores a result in place of a permission.
    close: fn(String, String, String) -> Result(Closing, StoreError),
    store_result: fn(String, String, String) -> Result(Nil, StoreError),
    /// Keeps the answer to a call that has its record elsewhere.
    keep_answer: fn(Start, String) -> Result(Nil, StoreError),
    /// The last answers in a session of the tools of a server.
    answers: fn(String, String) -> Result(List(Shown), StoreError),
  )
}

/// A line of a plan to write down.
pub type NewStep {
  NewStep(
    number: Int,
    digest: String,
    /// The places in its answer from which later lines take values.
    wanted: List(String),
    tool: String,
  )
}

/// How far a plan came. `tool` is that of the first line that is not done, and
/// `stopped` says why it was not. Both may be empty.
pub type PlanEnd {
  PlanEnd(list_id: String, calls: Int, done: Int, tool: String, stopped: String)
}

pub type Step {
  Step(
    digest: String,
    wanted: List(String),
    /// The line before it is done, or there is none.
    may_go: Bool,
    /// How many looks of a line that waits are over.
    looks: Int,
    /// The next look comes later.
    waits: Bool,
  )
}

/// The lines of plans. The first texts are the turn and the list.
pub type Steps {
  Steps(
    keep: fn(String, String, List(NewStep)) -> Result(Nil, StoreError),
    find: fn(String, String, Int) -> Result(Option(Step), StoreError),
    /// The values that were found in the answers of these lines.
    values: fn(String, String, List(Int)) ->
      Result(List(#(Int, List(#(String, Value)))), StoreError),
    /// Ends a line. Whatever ended it first stays.
    finish: fn(String, String, Int, List(#(String, Value))) ->
      Result(Nil, StoreError),
    /// Ends a look, the second number, and lets the line wait for the next. When
    /// its time in minutes, the last number, is over, nothing changes.
    look_again: fn(String, String, Int, Int, Int) -> Result(Nil, StoreError),
    /// Keeps why a line did not get done, the last text.
    stop: fn(String, String, Int, String) -> Result(Nil, StoreError),
    /// All plans of a turn.
    ends: fn(String) -> Result(List(PlanEnd), StoreError),
  )
}
