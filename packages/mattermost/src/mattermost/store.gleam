//// The store of the module over PostgreSQL, and the steps that the module takes
//// on it. Of a link code the tables hold only the digest.

import gleam/option.{type Option, None}
import gleam/result
import mattermost/accounts/handler
import mattermost/accounts/postgres as accounts
import mattermost/hold/postgres as holds
import mattermost/pass/postgres as passes
import mattermost/ports
import mattermost/posts/postgres as posts
import mattermost/restored/postgres as restored
import pog

pub fn postgres(db: pog.Connection) -> ports.Store {
  ports.Store(
    add_code: fn(person, digest, ttl) {
      accounts.add_code(db, person, digest, ttl)
    },
    link: fn(digest, user) { accounts.link(db, digest, user) },
    person_of: accounts.person_of(db, _),
    unlink: accounts.unlink(db, _),
    is_handled: posts.is_handled(db, _),
    handled: fn(post, channel, user) { posts.handled(db, post, channel, user) },
    accepted: posts.accepted(db, _),
    pending: fn() { posts.pending(db) },
    cards: fn(user, channel, prefix) { posts.cards(db, user, channel, prefix) },
    done: posts.done(db, _),
    card_sent: fn(post, approval, digest) {
      posts.card_sent(db, post, approval, digest)
    },
    cursor: posts.cursor(db, _),
    move_cursor: fn(channel, ms) { posts.move_cursor(db, channel, ms) },
    floor: fn() { restored.floor(db) },
    hold: fn(channel, reason, ms) { holds.hold(db, channel, reason, ms) },
    held: holds.held(db, _),
    release: holds.release(db, _),
    take_pass: fn(holder, ms) { passes.take(db, holder, ms) },
    keep_pass: fn(holder, ms) { passes.keep(db, holder, ms) },
    leave_pass: passes.leave(db, _),
    chat_of: posts.chat_of(db, _),
  )
}

pub fn link(
  store: ports.Store,
  code: String,
  user_id: String,
) -> Result(Option(String), ports.Failure) {
  handler.link(store, code, user_id)
}

pub fn person_of(
  store: ports.Store,
  user_id: String,
) -> Result(Option(String), ports.Failure) {
  store.person_of(user_id)
}

pub fn unlink(
  store: ports.Store,
  person_id: String,
) -> Result(Nil, ports.Failure) {
  store.unlink(person_id)
}

pub fn floor(store: ports.Store) -> Result(Int, ports.Failure) {
  store.floor()
}

pub fn is_handled(
  store: ports.Store,
  post_id: String,
) -> Result(Bool, ports.Failure) {
  store.is_handled(post_id)
}

pub fn handled(
  store: ports.Store,
  post_id: String,
  channel_id: String,
  user_id: String,
) -> Result(Nil, ports.Failure) {
  store.handled(post_id, channel_id, user_id)
}

pub fn accepted(
  store: ports.Store,
  post_id: String,
  channel_id: String,
  user_id: String,
  person_id: String,
  session_id: String,
  sequence: Int,
) -> Result(Nil, ports.Failure) {
  store.accepted(ports.Message(
    post_id:,
    channel_id:,
    user_id:,
    person_id:,
    session_id:,
    sequence:,
    card: None,
  ))
}

pub fn pending(
  store: ports.Store,
) -> Result(List(ports.Message), ports.Failure) {
  store.pending()
}

pub fn cards(
  store: ports.Store,
  user_id: String,
  channel_id: String,
  prefix: String,
) -> Result(List(ports.Message), ports.Failure) {
  store.cards(user_id, channel_id, prefix)
}

pub fn done(store: ports.Store, post_id: String) -> Result(Nil, ports.Failure) {
  store.done(post_id)
}

pub fn card_sent(
  store: ports.Store,
  post_id: String,
  approval_id: String,
  action_digest: String,
) -> Result(Nil, ports.Failure) {
  store.card_sent(post_id, approval_id, action_digest)
}

pub fn cursor(
  store: ports.Store,
  channel_id: String,
) -> Result(Int, ports.Failure) {
  store.cursor(channel_id)
}

pub fn move_cursor(
  store: ports.Store,
  channel_id: String,
  cursor_ms: Int,
) -> Result(Nil, ports.Failure) {
  store.move_cursor(channel_id, cursor_ms)
}

pub fn held(
  store: ports.Store,
  channel_id: String,
) -> Result(Option(ports.Hold), ports.Failure) {
  store.held(channel_id)
}

pub fn release(
  store: ports.Store,
  channel_id: String,
) -> Result(Nil, ports.Failure) {
  store.release(channel_id)
}

/// Runs `pass` unless another hub runs one now. `keep` renews the lease and
/// says whether it is still ours, so ask it before each message. A pass that
/// crashes or stops leaves the lease to run out.
pub fn alone(
  store: ports.Store,
  holder: String,
  lease_ms: Int,
  pass: fn(fn() -> Bool) -> Nil,
) -> Result(Nil, ports.Failure) {
  use taken <- result.try(store.take_pass(holder, lease_ms))
  case taken {
    False -> Ok(Nil)
    True -> {
      pass(fn() { store.keep_pass(holder, lease_ms) == Ok(True) })
      store.leave_pass(holder)
    }
  }
}

/// The account and the direct channel to write to a person who did not write
/// now, none while they are not linked.
pub fn chat_of(
  store: ports.Store,
  person_id: String,
) -> Result(Option(#(String, String)), ports.Failure) {
  store.chat_of(person_id)
}
