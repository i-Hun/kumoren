//// A message of a program that the hub has taken, and what both kinds of
//// answer to it say (ADR-0117).

import gleam/option
import hub/openai_watch as watch
import hub/openai_wire.{type Completion, Completion} as wire

/// Names the conversation that a request goes on, and the one that it got.
pub const conversation_header = "x-kumonren-conversation"

pub const look_every_ms = 500

/// A message of a program that the hub has taken.
pub type Taken {
  Taken(asked: watch.Asked, conversation: String, completion: Completion)
}

/// The completion is named after the turn, once there is one.
pub fn named(completion: Completion, progress: watch.Progress) -> Completion {
  Completion(
    ..completion,
    id: wire.completion_id(option.unwrap(progress.turn, "queued")),
  )
}

pub fn failure(taken: Taken, code: String) -> String {
  "no answer came: " <> code <> "; the conversation is " <> taken.conversation
}

pub fn note_after(said: Bool, note: String) -> String {
  case said {
    True -> "\n\n" <> note
    False -> note
  }
}
