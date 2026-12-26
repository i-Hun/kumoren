//// This module contains the code to run the sql queries defined in
//// `./src/mattermost/posts/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/option.{type Option}
import pog

/// A post with nothing left to do. What the chat delivered of it is not needed now.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn add_handled(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  arg_3: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A post with nothing left to do. What the chat delivered of it is not needed now.
with forgotten as (delete from mattermost.delivered_post where post_id = $1)
insert into mattermost.post (post_id, channel_id, mattermost_user_id, done_at)
values ($1, $2, $3, clock_timestamp())
on conflict (post_id) do nothing;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A post that became a message and waits for its result.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn add_message(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  arg_3: String,
  arg_4: String,
  arg_5: String,
  arg_6: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A post that became a message and waits for its result.
with forgotten as (delete from mattermost.delivered_post where post_id = $1)
insert into mattermost.post
  (post_id, channel_id, mattermost_user_id, person_id, session_id, sequence)
values ($1, $2, $3, $4, $5, $6)
on conflict (post_id) do nothing;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.parameter(pog.text(arg_4))
  |> pog.parameter(pog.text(arg_5))
  |> pog.parameter(pog.int(arg_6))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `ask_again` query
/// defined in `./src/mattermost/posts/sql/ask_again.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type AskAgainRow {
  AskAgainRow(channel_id: String, since_ms: Int)
}

/// The channels that were read, and from when on each is asked for what was
/// written while nothing was delivered: from a minute before the last message
/// that was read, and never more than a day back.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn ask_again(
  db: pog.Connection,
) -> Result(pog.Returned(AskAgainRow), pog.QueryError) {
  let decoder = {
    use channel_id <- decode.field(0, decode.string)
    use since_ms <- decode.field(1, decode.int)
    decode.success(AskAgainRow(channel_id:, since_ms:))
  }

  "-- The channels that were read, and from when on each is asked for what was
-- written while nothing was delivered: from a minute before the last message
-- that was read, and never more than a day back.
select
  channel_id,
  coalesce(
    greatest(
      cursor_ms - 60000,
      (extract(epoch from clock_timestamp()) * 1000)::bigint - 86400000),
    0) as since_ms
from mattermost.channel
order by cursor_ms desc;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// The card that the person got last.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn card_sent(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  action_digest: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- The card that the person got last.
update mattermost.post set approval_id = $2, action_digest = $3
where post_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(action_digest))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `cards` query
/// defined in `./src/mattermost/posts/sql/cards.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type CardsRow {
  CardsRow(
    post_id: String,
    channel_id: String,
    mattermost_user_id: String,
    person_id: String,
    session_id: String,
    sequence: Int,
    approval_id: Option(String),
    action_digest: Option(String),
  )
}

/// The cards shown to this account in this channel whose id starts so. A thread
/// `<channel>:<thread>` counts as its channel.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn cards(
  db: pog.Connection,
  mattermost_user_id: String,
  arg_2: String,
  arg_3: String,
) -> Result(pog.Returned(CardsRow), pog.QueryError) {
  let decoder = {
    use post_id <- decode.field(0, decode.string)
    use channel_id <- decode.field(1, decode.string)
    use mattermost_user_id <- decode.field(2, decode.string)
    use person_id <- decode.field(3, decode.string)
    use session_id <- decode.field(4, decode.string)
    use sequence <- decode.field(5, decode.int)
    use approval_id <- decode.field(6, decode.optional(decode.string))
    use action_digest <- decode.field(7, decode.optional(decode.string))
    decode.success(CardsRow(
      post_id:,
      channel_id:,
      mattermost_user_id:,
      person_id:,
      session_id:,
      sequence:,
      approval_id:,
      action_digest:,
    ))
  }

  "-- The cards shown to this account in this channel whose id starts so. A thread
-- `<channel>:<thread>` counts as its channel.
select
  post_id,
  channel_id,
  mattermost_user_id,
  coalesce(person_id, '') as person_id,
  coalesce(session_id, '') as session_id,
  coalesce(sequence, 0) as sequence,
  approval_id,
  action_digest
from mattermost.post
where mattermost_user_id = $1
  and split_part(channel_id, ':', 1) = split_part($2, ':', 1)
  and approval_id is not null
  and sequence is not null
  and starts_with(approval_id, $3);
"
  |> pog.query
  |> pog.parameter(pog.text(mattermost_user_id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `chat_of` query
/// defined in `./src/mattermost/posts/sql/chat_of.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ChatOfRow {
  ChatOfRow(mattermost_user_id: String, channel_id: String)
}

/// The linked account of a person and the direct channel that it wrote in last.
/// A thread `<channel>:<thread>` counts as its channel.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn chat_of(
  db: pog.Connection,
  a_person_id: String,
) -> Result(pog.Returned(ChatOfRow), pog.QueryError) {
  let decoder = {
    use mattermost_user_id <- decode.field(0, decode.string)
    use channel_id <- decode.field(1, decode.string)
    decode.success(ChatOfRow(mattermost_user_id:, channel_id:))
  }

  "-- The linked account of a person and the direct channel that it wrote in last.
-- A thread `<channel>:<thread>` counts as its channel.
select
  a.mattermost_user_id,
  split_part(p.channel_id, ':', 1) as channel_id
from mattermost.account a
join mattermost.post p on p.mattermost_user_id = a.mattermost_user_id
where a.person_id = $1
order by p.created_at desc
limit 1;
"
  |> pog.query
  |> pog.parameter(pog.text(a_person_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `is_handled` query
/// defined in `./src/mattermost/posts/sql/is_handled.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type IsHandledRow {
  IsHandledRow(handled: Bool)
}

/// Whether a post was handled before.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn is_handled(
  db: pog.Connection,
  post_id: String,
) -> Result(pog.Returned(IsHandledRow), pog.QueryError) {
  let decoder = {
    use handled <- decode.field(0, decode.bool)
    decode.success(IsHandledRow(handled:))
  }

  "-- Whether a post was handled before.
select exists (
  select 1 from mattermost.post where post_id = $1
) as handled;
"
  |> pog.query
  |> pog.parameter(pog.text(post_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Nothing is left to deliver.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn mark_done(
  db: pog.Connection,
  post_id: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Nothing is left to deliver.
update mattermost.post set done_at = clock_timestamp()
where post_id = $1 and done_at is null;
"
  |> pog.query
  |> pog.parameter(pog.text(post_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A cursor never goes back.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn move_cursor(
  db: pog.Connection,
  arg_1: String,
  arg_2: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A cursor never goes back.
insert into mattermost.channel (channel_id, cursor_ms) values ($1, $2)
on conflict (channel_id)
do update set cursor_ms = greatest(mattermost.channel.cursor_ms, excluded.cursor_ms);
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.int(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `pending` query
/// defined in `./src/mattermost/posts/sql/pending.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type PendingRow {
  PendingRow(
    post_id: String,
    channel_id: String,
    mattermost_user_id: String,
    person_id: String,
    session_id: String,
    sequence: Int,
    approval_id: Option(String),
    action_digest: Option(String),
  )
}

/// Messages whose result was not delivered yet, the oldest first.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn pending(
  db: pog.Connection,
) -> Result(pog.Returned(PendingRow), pog.QueryError) {
  let decoder = {
    use post_id <- decode.field(0, decode.string)
    use channel_id <- decode.field(1, decode.string)
    use mattermost_user_id <- decode.field(2, decode.string)
    use person_id <- decode.field(3, decode.string)
    use session_id <- decode.field(4, decode.string)
    use sequence <- decode.field(5, decode.int)
    use approval_id <- decode.field(6, decode.optional(decode.string))
    use action_digest <- decode.field(7, decode.optional(decode.string))
    decode.success(PendingRow(
      post_id:,
      channel_id:,
      mattermost_user_id:,
      person_id:,
      session_id:,
      sequence:,
      approval_id:,
      action_digest:,
    ))
  }

  "-- Messages whose result was not delivered yet, the oldest first.
select
  post_id,
  channel_id,
  mattermost_user_id,
  coalesce(person_id, '') as person_id,
  coalesce(session_id, '') as session_id,
  coalesce(sequence, 0) as sequence,
  approval_id,
  action_digest
from mattermost.post
where done_at is null and sequence is not null
order by created_at, post_id;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `read_cursor` query
/// defined in `./src/mattermost/posts/sql/read_cursor.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ReadCursorRow {
  ReadCursorRow(cursor_ms: Int)
}

/// Nothing before the floor of a restore is read, also in a new channel.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn read_cursor(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(ReadCursorRow), pog.QueryError) {
  let decoder = {
    use cursor_ms <- decode.field(0, decode.int)
    decode.success(ReadCursorRow(cursor_ms:))
  }

  "-- Nothing before the floor of a restore is read, also in a new channel.
select greatest(
  coalesce((select cursor_ms from mattermost.channel where channel_id = $1), 0),
  coalesce((select floor_ms from mattermost.restored), 0)
) as cursor_ms;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
