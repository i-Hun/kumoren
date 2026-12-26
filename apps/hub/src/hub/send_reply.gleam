//// What the hub answers the engine about one `send` call that no longer waits.

import gleam/int
import gleam/json
import hub/reply
import wisp.{type Response}

pub const unknown_text =
  "outcome unknown: it may or may not have been done, and this call will not be sent again. Check what happened before you make a new one"

/// The result of the call, which the model reads.
pub fn done(text: String) -> Response {
  answered("done", text)
}

/// What the model reads when a server said no with this HTTP status.
pub fn rejected(status: Int) -> String {
  "not done: the answer was HTTP "
  <> int.to_string(status)
  <> " and no result. The server of this tool refused the call: a key that is missing or wrong, too many calls, or a block of this installation's address. Tell the person, so that whoever runs the installation can fix it"
}

/// The engine may make the calls of the list now, each as a call of its own. Those
/// of a plan go one by one.
pub fn ready(plan: Bool) -> Response {
  answered("ready", case plan {
    True -> "in_order"
    False -> ""
  })
}

/// Nothing can be told yet. The engine puts the turn down (ADR-0051).
pub fn waiting() -> Response {
  reply.ok([#("state", json.string("waiting"))], 200)
}

/// Nobody knows whether the call reached the receiver. The engine must not take
/// this for a result: it stops the calls that follow.
pub fn unknown() -> Response {
  answered("unknown", unknown_text)
}

fn answered(state: String, content: String) -> Response {
  reply.ok(
    [#("state", json.string(state)), #("content", json.string(content))],
    200,
  )
}
