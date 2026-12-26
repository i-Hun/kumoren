//// A chat as a surface of the personal agent, Mattermost, Slack, Telegram,
//// Discord, Microsoft Teams or WhatsApp: its API, the links to people and the
//// handled posts. The words of Mattermost name the parts for all.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import mattermost/accounts/handler as accounts
import mattermost/delivered
import mattermost/discord/session
import mattermost/discord/web as discord_web
import mattermost/listing
import mattermost/ports
import mattermost/rest
import mattermost/restored/postgres as restored_postgres
import mattermost/since_restore
import mattermost/slack/receive
import mattermost/slack/web as slack_web
import mattermost/store
import mattermost/surface
import mattermost/teams/postgres as teams_addresses
import mattermost/teams/receive as teams_receive
import mattermost/teams/web as teams_web
import mattermost/telegram/receive as telegram_receive
import mattermost/telegram/web as telegram_web
import mattermost/text
import mattermost/whatsapp/chats
import mattermost/whatsapp/receive as whatsapp_receive
import mattermost/whatsapp/send as whatsapp_send
import mattermost/whatsapp/web as whatsapp_web
import mattermost/words
import pog

/// Its functions are for this module.
pub type Store =
  ports.Store

/// After `Unavailable` the outcome may be unknown; every step here may be
/// repeated.
pub type Failure =
  ports.Failure

/// A post that became a message of a session.
pub type Message =
  ports.Message

/// The question shown last for a post, and the digest of its action.
pub type Card =
  ports.Card

/// How long a link code works.
pub const code_seconds = 600

/// The longest message that Mattermost takes, in characters.
pub const message_limit = text.message_limit

/// The text as Mattermost takes it.
pub const limit = text.limit

/// The chat of the installation.
pub type Surface =
  surface.Surface

pub const on_mattermost = surface.Mattermost

pub const on_slack = surface.Slack

pub const on_telegram = surface.Telegram

pub const on_discord = surface.Discord

pub const on_teams = surface.Teams

pub const surface_name = surface.name

/// The conversation of a person that the posts open.
pub const conversation = surface.conversation

pub const strong = surface.strong

/// A block that shows the text as it is: nothing in it is a link or an image.
pub const code_block = surface.code_block

/// Of a link code the tables hold only the digest.
pub fn postgres(db: pog.Connection) -> Store {
  store.postgres(db)
}

/// A one-time code for this person. It replaces their open one.
pub fn issue_code(store: Store, person_id: String) -> Result(String, Failure) {
  accounts.issue(store, person_id, code_seconds)
}

/// `issue_code` with a life of its own, for tests of an expired code.
pub fn issue_code_for(
  store: Store,
  person_id: String,
  ttl_seconds ttl_seconds: Int,
) -> Result(String, Failure) {
  accounts.issue(store, person_id, ttl_seconds)
}

/// Code and account; who is linked now, `None` for a wrong or old code.
pub const link = store.link

/// `None` for an account that nobody linked.
pub const person_of = store.person_of

/// Also drops the open code of the person.
pub const unlink = store.unlink

/// Whether the post was seen before, with or without a result.
pub const is_handled = store.is_handled

/// Keeps a post that has no result to wait for.
pub const handled = store.handled

/// Keeps a post that became the message `sequence` of a session.
pub const accepted = store.accepted

/// Messages whose result was not delivered yet, the oldest first.
pub const pending = store.pending

/// Posts whose last card has an approval id that begins with `prefix`.
pub const cards = store.cards

/// Nothing is left to deliver for this post.
pub const done = store.done

/// Keeps which question the person saw last for this post.
pub const card_sent = store.card_sent

/// Milliseconds, 0 for a new channel; never before `floor`.
pub const cursor = store.cursor

/// A cursor never goes back.
pub const move_cursor = store.move_cursor

/// Why the posts of a channel wait, `sign_in` or `no_answer`.
pub type Reason =
  ports.Reason

pub type Hold =
  ports.Hold

pub type Held =
  ports.Held

pub const sign_in = ports.SignIn

pub const no_answer = ports.NoAnswer

/// The posts of this channel wait. `is_new` when it did not wait for this reason
/// before, so that the bot says it once; `seconds` count from then.
pub fn hold(
  store: Store,
  channel_id: String,
  reason: Reason,
  seen_ms seen_ms: Int,
) -> Result(Held, Failure) {
  store.hold(channel_id, reason, seen_ms)
}

pub const held = store.held

pub const release = store.release

/// A pass of one hub at a time over the chat.
pub const alone = store.alone

/// Account and direct channel of a linked person.
pub const chat_of = store.chat_of

/// What `restored` did.
pub type Restored {
  Restored(codes: Int, links: Int, posts: Int)
}

/// Drops every link code and every link of an account, closes every post that
/// waits for a result, forgets which channels wait and lets no post written
/// before now be read again. `overlap_ms` is how far the reader looks back behind
/// a cursor. A repeat only moves the floor forward. For a restored database, by
/// the installation itself.
pub fn restored(
  db: pog.Connection,
  overlap_ms overlap_ms: Int,
) -> Result(Restored, Failure) {
  restored_postgres.restored(db, overlap_ms)
  |> result.map(fn(counts) {
    Restored(codes: counts.0, links: counts.1, posts: counts.2)
  })
}

/// The floor of the last restore in milliseconds, 0 without one. Nothing written
/// over the overlap before it is read, also when it was edited since.
pub const floor = store.floor

/// What a person asks for in a direct message.
pub type Command {
  Link(code: String)
  Approve(code: String)
  Deny(code: String)
  Stop
  /// `/start`, which Telegram sends when a person opens the bot.
  Start
  Message
}

/// A command is its word and a code, or `stop`, and nothing else.
pub fn command(text: String) -> Command {
  words.command(text, Link, Approve, Deny, Stop, Start, Message)
}

/// The channel is not a direct one of the bot with another account.
pub type NoPartner {
  NoPartner(channel: String)
}

/// The other account of a direct channel of the bot, `<id1>__<id2>`.
pub fn partner(name: String, bot bot: String) -> Result(String, NoPartner) {
  case string.split(name, "__") {
    [first, second] if first == bot && second != bot -> Ok(second)
    [first, second] if second == bot && first != bot -> Ok(first)
    _ -> Error(NoPartner(channel: name))
  }
}

/// A channel that the bot is in. `last_post_at` is in milliseconds.
pub type Channel {
  /// `kind` "D" is a direct channel of two accounts.
  Channel(id: String, kind: String, name: String, last_post_at: Int)
}

/// A post as Mattermost holds it now. Times are in milliseconds; `delete_at` is
/// 0 unless it was deleted.
pub type Post {
  /// `kind` is empty for a post of a person.
  Post(
    id: String,
    user_id: String,
    message: String,
    kind: String,
    create_at: Int,
    delete_at: Int,
    files: List(File),
  )
}

/// A file of a post.
pub type File {
  File(id: String, name: String, bytes: Int)
}

/// The most files of one post.
pub const post_files = 10

/// Why a call of the bot failed. It never holds the token or a body.
pub type ApiFailure =
  rest.Failure

/// The server answered with this status, which is not 2xx.
pub const refused = rest.Refused

/// Nothing goes out until the account writes again.
pub const outside_window = rest.OutsideWindow

/// The file is larger than the bot takes.
pub const over_limit = rest.OverLimit

/// Why, in words for the log.
pub const api_failure_to_string = rest.failure_to_string

/// The direct channel behind `<channel>:<thread>`, the id of a thread.
pub const direct = words.direct

/// An uploaded file: its id on the chat, or the file itself, for a chat that
/// takes a file only with the message that shows it.
pub type Upload {
  Stored(id: String)
  Held(name: String, content: BitArray)
}

/// The calls of the bot.
pub type Api {
  Api(
    surface: Surface,
    me: fn() -> Result(String, ApiFailure),
    channels: fn() -> Result(List(Channel), ApiFailure),
    /// Posts of a channel changed since this time in milliseconds.
    posts: fn(String, Int) -> Result(List(Post), ApiFailure),
    /// Channel, message and up to `post_files` uploaded files.
    send: fn(String, String, List(Upload)) -> Result(Nil, ApiFailure),
    /// The content of a file; `None` if the bot cannot have it.
    file: fn(String) -> Result(Option(BitArray), ApiFailure),
    /// Channel, name and content; what `send` takes.
    upload: fn(String, String, BitArray) -> Result(Upload, ApiFailure),
  )
}

/// The REST API v4 at this address, with the token of the bot.
pub fn http(url: String, token: String) -> Api {
  let base = url <> "/api/v4"
  Api(
    surface: surface.Mattermost,
    me: listing.me(base, token),
    channels: listing.all(base, token, Channel),
    posts: listing.since(base, token, Post, File),
    send: fn(channel_id, message, files) {
      rest.send(base, token, channel_id, message, ids(files))
    },
    file: fn(file_id) {
      use id <- result.try(rest.identifier(file_id))
      rest.get_file(base <> "/files/" <> id, token)
    },
    upload: fn(channel_id, name, content) {
      rest.upload(base, token, channel_id, name, content) |> result.map(Stored)
    },
  )
}

/// The name that a direct channel of Slack gives the bot. Slack delivers only
/// the messages of the other account, so the bot need not know its own.
const slack_bot = "slack"

/// The bot of Slack, with its token. The messages that it reads are those that
/// `slack_receive` kept.
pub fn slack(db: pog.Connection, token: String) -> Api {
  slack_at(db, slack_web.slack.api, slack_web.slack.files, token)
}

/// `slack` against another address, for a stand-in of Slack in tests. `files`
/// is how every address of a file begins.
pub fn slack_at(
  db: pog.Connection,
  api api: String,
  files files: String,
  token token: String,
) -> Api {
  let hosts = slack_web.Hosts(api:, files:)
  delivering(
    db,
    surface.Slack,
    me: slack_bot,
    send: fn(channel_id, message, files) {
      slack_web.send(hosts, token, channel_id, message, ids(files))
    },
    file: slack_web.file(hosts, token, _),
    upload: fn(_, name, content) {
      slack_web.upload(hosts, token, name, content) |> result.map(Stored)
    },
  )
}

pub const telegram_api = telegram_web.api

/// The bot of Telegram, with its token. The messages that it reads are those
/// that `telegram_poll` kept. `api` is another address only for a stand-in of
/// Telegram in tests.
pub fn telegram(
  db: pog.Connection,
  api api: String,
  token token: String,
) -> Api {
  delivering(
    db,
    surface.Telegram,
    me: "telegram",
    send: one_by_one(
      fn(chat, text) { telegram_web.send_message(api, token, chat, text) },
      fn(chat, name, content) {
        telegram_web.send_document(api, token, chat, name, content)
      },
    ),
    file: telegram_web.file(api, token, _),
    upload: fn(_, name, content) { Ok(Held(name:, content:)) },
  )
}

/// Where Discord is, and another place only for a stand-in of it in tests.
pub type DiscordHosts =
  discord_web.Hosts

pub const discord_hosts = discord_web.discord

/// Where a stand-in of Discord is. Its Gateway may be without TLS.
pub const discord_stand_in = discord_web.stand_in

/// The bot of Discord, with its token. The messages that it reads are those
/// that `discord_hear` kept.
pub fn discord(
  db: pog.Connection,
  hosts hosts: DiscordHosts,
  token token: String,
) -> Api {
  delivering(
    db,
    surface.Discord,
    me: "discord",
    send: one_by_one(
      fn(chat, text) { discord_web.send_message(hosts, token, chat, text) },
      fn(chat, name, content) {
        discord_web.send_file(hosts, token, chat, name, content)
      },
    ),
    file: discord_web.file(hosts, token, _),
    upload: fn(_, name, content) { Ok(Held(name:, content:)) },
  )
}

/// What a client of Discord has to say about itself.
pub const discord_user_agent = discord_web.user_agent

/// What one connection to the Gateway leaves for the next.
pub type DiscordSession =
  session.Session

pub const discord_session = session.new

/// Where the next connection goes: back to its session, or to a new one.
pub const discord_address = session.address

/// Keeps what a frame brought and says what to do next.
pub const discord_hear = since_restore.discord_hear

/// The frame that says that the hub is there.
pub const discord_beat = session.beat

/// Reads what was written while no session held from the history of the channels
/// that were written in before. The answer names the channels that failed.
pub const discord_catch_up = since_restore.discord_catch_up

/// Why a poll did not go on.
pub type NotPolled =
  telegram_receive.NotPolled

/// Keeps what was written from `offset` on, waiting up to `wait_seconds`. The
/// answer is the offset of the next call, which confirms all before it.
pub const telegram_poll = since_restore.telegram_poll

/// An application of Teams: its id, its secret and the id of its tenant.
pub type TeamsBot =
  teams_web.Bot

pub const teams_bot = teams_web.Bot

/// Where Microsoft is, or for tests a stand-in of it.
pub type TeamsHosts =
  teams_web.Hosts

pub const teams_hosts = teams_web.teams

pub const teams_stand_in = teams_web.stand_in

/// The bot of Teams. It reads what `teams_receive` kept, and posts no files.
/// `now` is the clock in milliseconds.
pub fn teams(
  db: pog.Connection,
  hosts hosts: TeamsHosts,
  bot bot: TeamsBot,
  now now: fn() -> Int,
) -> Api {
  delivering(
    db,
    surface.Teams,
    me: "teams",
    send: fn(channel_id, message, _) {
      case teams_addresses.find(db, channel_id) {
        Ok(Some(to)) ->
          teams_web.send(
            hosts,
            bot,
            service_url: to.service_url,
            conversation: to.conversation,
            message:,
            now_ms: now(),
          )
        Ok(None) -> Error(rest.UnexpectedId(channel_id))
        Error(_) -> Error(rest.Unstored)
      }
    },
    // A file of Teams takes a certificate of the application to be read, and
    // the consent of the person for each one to be posted.
    file: fn(_) { Ok(None) },
    upload: fn(_, _, _) { Error(rest.NoFiles) },
  )
}

/// Why a call of the Bot Connector was not taken.
pub type TeamsRefused =
  teams_receive.Refused

/// The status to answer such a call with, and a word for it.
pub const teams_answer = teams_receive.answer

/// Checks a call of the Bot Connector and keeps what a person wrote.
pub const teams_receive = teams_receive.receive

/// Where the bot of WhatsApp calls, its access token, the id of its number and
/// the name and language of an approved template.
pub const whatsapp_cloud = whatsapp_web.Cloud

/// The bot against the addresses of Meta.
pub const whatsapp_of_meta = whatsapp_web.of_meta

/// The bot of WhatsApp. It reads what `whatsapp_receive` kept.
pub fn whatsapp(db: pog.Connection, cloud: whatsapp_web.Cloud) -> Api {
  delivering(
    db,
    surface.WhatsApp,
    me: "whatsapp",
    send: one_by_one(
      whatsapp_send.text(db, cloud),
      whatsapp_send.file(db, cloud),
    ),
    file: whatsapp_web.file(cloud, _),
    upload: fn(_, name, content) {
      whatsapp_web.takes(name, content) |> result.replace(Held(name:, content:))
    },
  )
}

/// Whether the call of the webhook carries the signature of the app.
pub const whatsapp_signed = whatsapp_receive.signed

/// Keeps what a call of the webhook says of the number with this id.
pub const whatsapp_receive = since_restore.whatsapp_receive

/// What did not arrive on WhatsApp: `why` is `reply_window` or `refused:<code>`.
pub type NotSent =
  chats.Held

/// `None` while everything arrived at the account of this person.
pub const whatsapp_not_sent = chats.of_person

/// A chat that delivers what people write. It is read from the database.
fn delivering(
  db: pog.Connection,
  surface: Surface,
  me me: String,
  send send: fn(String, String, List(Upload)) -> Result(Nil, ApiFailure),
  file file: fn(String) -> Result(Option(BitArray), ApiFailure),
  upload upload: fn(String, String, BitArray) -> Result(Upload, ApiFailure),
) -> Api {
  Api(
    surface:,
    me: fn() { Ok(me) },
    channels: delivered.listed(db, me, Channel),
    posts: delivered.posts(db, Post, File),
    send:,
    file:,
    upload:,
  )
}

/// Sends a text and then each file, for a chat that takes a file only with the
/// message that shows it.
fn one_by_one(
  text: fn(String, String) -> Result(Nil, ApiFailure),
  document: fn(String, String, BitArray) -> Result(Nil, ApiFailure),
) -> fn(String, String, List(Upload)) -> Result(Nil, ApiFailure) {
  fn(chat, message, files) {
    use _ <- result.try(text(chat, message))
    use file <- list.try_each(files)
    case file {
      Held(name:, content:) -> document(chat, name, content)
      // Such a chat gives no id before a file is shown.
      Stored(id:) -> Error(rest.UnexpectedId(id))
    }
  }
}

/// The ids of files that a chat holds.
fn ids(files: List(Upload)) -> List(String) {
  use file <- list.filter_map(files)
  case file {
    Stored(id:) -> Ok(id)
    Held(..) -> Error(Nil)
  }
}

/// The address of a new websocket of Socket Mode, with the token of the app.
pub fn slack_open(token: String) -> Result(String, ApiFailure) {
  slack_web.open(slack_web.slack, token)
}

/// `slack_open` against another address, for a stand-in of Slack in tests.
pub const slack_open_at = slack_web.open_at

/// What to do with a frame of the websocket: what to send back, so that Slack
/// does not send it again, and whether the connection is at its end.
pub type Heard =
  receive.Heard

/// Why a frame was not taken. Without a reply Slack sends it again.
pub type NotHeard =
  receive.NotHeard

/// Keeps the message of a frame before it says that it has it.
pub const slack_receive = receive.receive
