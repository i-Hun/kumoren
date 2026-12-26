//// What the module needs from outside: a store of codes, links and posts.

import gleam/option.{type Option}

/// Why the store did not do a step.
pub type Failure {
  /// Not executed, or the outcome is unknown.
  Unavailable
  Defect(detail: String)
}

/// A post that became a message of a session, and the card shown for it last.
pub type Message {
  Message(
    post_id: String,
    channel_id: String,
    user_id: String,
    person_id: String,
    session_id: String,
    sequence: Int,
    card: Option(Card),
  )
}

/// Why the posts of a channel wait.
pub type Reason {
  /// Their person has to sign in once.
  SignIn
  /// Nobody could say whether their person may start work.
  NoAnswer
}

/// `seen_ms` is the last post of the channel when it was read.
pub type Hold {
  Hold(reason: Reason, seen_ms: Int)
}

/// What became of a call that lets a channel wait.
pub type Held {
  Held(
    /// It did not wait for this reason before.
    is_new: Bool,
    /// How long it has waited for it.
    seconds: Int,
  )
}

/// The question that a card shows, and the digest of the action it asks for.
pub type Card {
  Card(approval_id: String, action_digest: String)
}

/// Links, posts, cursors and the lease of a pass. Of a link code it gets only the digest.
pub type Store {
  Store(
    /// Person, digest of the code and its life in seconds.
    add_code: fn(String, String, Int) -> Result(Nil, Failure),
    /// Digest of a code and account; the person that is linked now.
    link: fn(String, String) -> Result(Option(String), Failure),
    person_of: fn(String) -> Result(Option(String), Failure),
    unlink: fn(String) -> Result(Nil, Failure),
    is_handled: fn(String) -> Result(Bool, Failure),
    /// Post, channel and account.
    handled: fn(String, String, String) -> Result(Nil, Failure),
    accepted: fn(Message) -> Result(Nil, Failure),
    pending: fn() -> Result(List(Message), Failure),
    /// Account, channel and the beginning of an approval id.
    cards: fn(String, String, String) -> Result(List(Message), Failure),
    done: fn(String) -> Result(Nil, Failure),
    /// Post, approval id and action digest.
    card_sent: fn(String, String, String) -> Result(Nil, Failure),
    cursor: fn(String) -> Result(Int, Failure),
    move_cursor: fn(String, Int) -> Result(Nil, Failure),
    /// The floor of a restore, 0 without one.
    floor: fn() -> Result(Int, Failure),
    /// Channel, reason and its last post. `True` when the reason is new.
    hold: fn(String, Reason, Int) -> Result(Held, Failure),
    held: fn(String) -> Result(Option(Hold), Failure),
    release: fn(String) -> Result(Nil, Failure),
    /// Holder and lease in milliseconds; `False` while another one has it.
    take_pass: fn(String, Int) -> Result(Bool, Failure),
    /// Renews it; `False` when another one has had it since.
    keep_pass: fn(String, Int) -> Result(Bool, Failure),
    leave_pass: fn(String) -> Result(Nil, Failure),
    /// Account and direct channel of a person.
    chat_of: fn(String) -> Result(Option(#(String, String)), Failure),
  )
}
