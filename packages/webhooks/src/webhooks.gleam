//// Tells a program that a turn has ended or waits for a person: the program of a
//// key about the conversations of the key, the one that a person named about all
//// of theirs. The message holds ids and a state; the program reads the rest with
//// its key or as the person. It is tried for a day, and what was missed can be
//// read as a list.
////
//// An `owner` is whose address it is: the id of a key, or `person_owner`.

import gleam/bit_array
import gleam/crypto
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import jobs
import pog
import storage
import webhooks/add_notice/postgres as add_postgres
import webhooks/address/postgres as address_postgres
import webhooks/deliver/handler as deliver_handler
import webhooks/deliver/postgres as deliver_postgres
import webhooks/domain
import webhooks/drop_old/postgres as drop_postgres
import webhooks/hosts
import webhooks/list_notices/postgres as list_postgres
import webhooks/ports
import webhooks/signature

/// The hosts that notices may go to.
pub type Hosts =
  List(hosts.Host)

/// Why a setting is no list of hosts.
pub type HostsError =
  hosts.HostsError

/// `secret` makes the secrets of all addresses. With another one every program
/// needs a new secret.
pub type Settings {
  Settings(hosts: Hosts, secret: String)
}

/// What has become of a turn.
pub type State {
  Done
  Failed
  Stopped
  /// The agent asked its person something and goes on after the answer.
  WaitsForPerson
}

/// What has become of a card of a board of a team.
pub type CardState {
  CardDone
  /// Its result waits for a person to accept it.
  CardInReview
  CardBlocked
}

/// Where the program of a key hears of its turns. Times are RFC 3339 in UTC.
pub type Address {
  Address(url: String, failing_since: Option(String))
}

/// Why no address was set.
pub type NotSet {
  /// Not an HTTP address, or one with a user, a fragment or odd characters.
  InvalidUrl
  /// The operator has not listed this host.
  HostNotListed
  NotStored(storage.Failure)
}

/// Whether a notice has arrived.
pub type Delivery {
  Delivered
  /// It is still tried.
  Pending
  /// It did not arrive within a day.
  Missed
}

/// What a notice tells of: a turn in a conversation, or an attempt at a card of
/// the board of the team of a key.
pub type About {
  OfTurn(turn_id: String, conversation: String, team: Option(String))
  OfCard(team: String, task_id: String, revision: Int)
}

/// One notice in the list. `event` is the type that the message has, such as `turn.done`.
pub type Listed {
  Listed(
    number: Int,
    event: String,
    about: About,
    created_at: String,
    delivery: Delivery,
  )
}

/// A message as it goes out: one POST of JSON.
pub type Request {
  Request(url: String, headers: List(#(String, String)), body: String)
}

/// Why a program has not taken a message.
pub type SendError =
  ports.SendError

/// The program answered with this status, which is not a 2xx one.
pub const other_status = ports.OtherStatus

/// The program took too long.
pub const no_answer = ports.NoAnswer

/// TLS failed.
pub const certificate_refused = ports.CertificateRefused

/// Nobody could be reached at the address.
pub const no_connection = ports.NoConnection

/// It ended before the answer was there.
pub const connection_broke = ports.ConnectionBroke

const queue = "webhooks"

/// More than the queue makes in a day, with at most five minutes between two. A
/// notice ends by its age, not by this number.
const attempts = 400

/// Longer than a try with the queries around it. A host with two addresses can
/// take `timeout_ms` for each connection and once more for the answer.
const lease_seconds = 30

const idle_ms = 1000

/// How long a program may take to answer. While it does, others wait.
pub const timeout_ms = 5000

/// Whose address a person has.
pub const person_owner = domain.person_owner

/// Hosts between commas, such as `hooks.example.com, *.example.org:8443`.
pub fn read_hosts(setting: String) -> Result(Hosts, HostsError) {
  hosts.read(setting)
}

/// Sends the notices of this owner to this address from now on, also those of the last
/// day that have not arrived. The answer is the new secret, which nobody can ask
/// for again.
pub fn turn_on(
  db: pog.Connection,
  settings: Settings,
  owner owner: String,
  url url: String,
) -> Result(String, NotSet) {
  use _host <- result.try(
    hosts.check(url, settings.hosts)
    |> result.map_error(fn(refused) {
      case refused {
        hosts.InvalidUrl -> InvalidUrl
        hosts.HostNotListed -> HostNotListed
      }
    }),
  )
  let salt =
    crypto.strong_random_bytes(16) |> bit_array.base64_url_encode(False)
  address_postgres.turn_on(db, owner, url, salt)
  |> result.replace(signature.shown(signature.secret(settings.secret, salt)))
  |> result.map_error(NotStored)
}

/// A repeat changes nothing. The notices so far can still be read.
pub fn turn_off(
  db: pog.Connection,
  owner owner: String,
) -> Result(Nil, storage.Failure) {
  address_postgres.turn_off(db, owner)
}

/// Switches every address off and says how many. For a restore; checks no right.
pub fn turn_off_every(db: pog.Connection) -> Result(Int, storage.Failure) {
  address_postgres.turn_off_every(db)
}

/// `None` while the program of the key hears nothing.
pub fn address(
  db: pog.Connection,
  owner owner: String,
) -> Result(Option(Address), storage.Failure) {
  use found <- result.map(address_postgres.read(db, owner))
  use address <- option.map(found)
  let address_postgres.Address(url:, failing_since:) = address
  Address(url:, failing_since:)
}

/// Adds a notice in the transaction of the change that it tells about, if the
/// owner has an address. `conversation` is the name that the owner knows.
pub fn add(
  tx: pog.Connection,
  owner owner: String,
  turn_id turn_id: String,
  conversation conversation: String,
  team team: Option(String),
  state state: State,
) -> Result(Nil, storage.Failure) {
  let state = domain.state_name(state_to_domain(state))
  let team = option.unwrap(team, "")
  add_postgres.add(tx, owner, turn_id, conversation, state, team)
  |> enqueued(tx, owner)
}

/// The same for an attempt at a card: its end, or that its result waits.
/// `revision` is the number of the attempt.
pub fn add_card(
  tx: pog.Connection,
  key_id key_id: String,
  team team: String,
  task_id task_id: String,
  revision revision: Int,
  state state: CardState,
) -> Result(Nil, storage.Failure) {
  let state = domain.card_state_name(card_to_domain(state))
  add_postgres.add_card(tx, key_id, team, task_id, revision, state)
  |> enqueued(tx, key_id)
}

/// Puts the job of a new notice into the queue.
fn enqueued(
  added: Result(Option(Int), storage.Failure),
  tx: pog.Connection,
  key_id: String,
) -> Result(Nil, storage.Failure) {
  use number <- result.try(added)
  case number {
    None -> Ok(Nil)
    Some(number) ->
      jobs.enqueue(
        tx,
        queue:,
        key: domain.id(key_id, number),
        payload: "",
        attempts:,
      )
      |> result.replace(Nil)
      |> result.map_error(not_enqueued)
  }
}

/// The notices of a key after a number, at most a hundred, the oldest first. No
/// number appears after a higher one, so a program can go on where it stopped.
pub fn after(
  db: pog.Connection,
  owner owner: String,
  number number: Int,
) -> Result(List(Listed), storage.Failure) {
  use found <- result.map(list_postgres.after(db, owner, number))
  use #(notice, delivery) <- list.map(found)
  Listed(
    number: notice.number,
    event: domain.event_type(notice.about),
    about: case notice.about {
      domain.Turn(turn_id:, conversation:, team:, ..) ->
        OfTurn(turn_id:, conversation:, team:)
      domain.Card(team:, task_id:, revision:, ..) ->
        OfCard(team:, task_id:, revision:)
    },
    created_at: notice.created_at,
    delivery: case delivery {
      list_postgres.Delivered -> Delivered
      list_postgres.Pending -> Pending
      list_postgres.Missed -> Missed
    },
  )
}

/// Deletes the notices that are older than this and says how many. Longer than
/// the day in which they are tried.
pub fn drop_old(
  db: pog.Connection,
  older_than_seconds older_than_seconds: Int,
) -> Result(Int, storage.Failure) {
  drop_postgres.drop(db, older_than_seconds)
}

/// Brings the notices to their programs, one by one. `send` makes one request,
/// follows no redirect and answers why the program has not taken the message;
/// the reason is kept, so it holds no secret.
pub fn worker(
  db: pog.Connection,
  settings: Settings,
  send: fn(Request) -> Result(Nil, SendError),
) -> jobs.Worker {
  use claim <- jobs.worker(queue:, lease_seconds:, idle_ms:)
  deliver(db, settings, send, claim.key)
}

/// One try of the job with this key.
pub fn deliver(
  db: pog.Connection,
  settings: Settings,
  send: fn(Request) -> Result(Nil, SendError),
  id: String,
) -> jobs.Outcome {
  case domain.read_id(id) {
    None -> jobs.give_up("a job without a notice")
    Some(#(key_id, number)) -> {
      let step =
        deliver_postgres.store(db, key_id, number)
        |> deliver_handler.handle(fn(message) {
          request(settings, id, message) |> result.try(send)
        })
      case step {
        deliver_handler.Finished -> jobs.done
        deliver_handler.Later(reason:) -> jobs.retry(reason)
        deliver_handler.GaveUp(reason:) -> jobs.give_up(reason)
      }
    }
  }
}

/// The operator may have changed the list since the address was set.
fn request(
  settings: Settings,
  id: String,
  message: ports.Message,
) -> Result(Request, SendError) {
  let ports.Message(notice:, url:, salt:, sent_at:) = message
  use _host <- result.map(
    hosts.check(url, settings.hosts)
    |> result.replace_error(ports.HostNotListed),
  )
  let body = domain.body(notice)
  let secret = signature.secret(settings.secret, salt)
  Request(url:, headers: signature.headers(secret, id, sent_at, body), body:)
}

fn state_to_domain(state: State) -> domain.State {
  case state {
    Done -> domain.Done
    Failed -> domain.Failed
    Stopped -> domain.Stopped
    WaitsForPerson -> domain.WaitsForPerson
  }
}

fn card_to_domain(state: CardState) -> domain.CardState {
  case state {
    CardDone -> domain.CardDone
    CardInReview -> domain.CardInReview
    CardBlocked -> domain.CardBlocked
  }
}

fn not_enqueued(refusal: jobs.EnqueueRefusal) -> storage.Failure {
  case refusal {
    jobs.NotEnqueued(jobs.TryAgain) -> storage.Unavailable
    jobs.NotEnqueued(jobs.Failed(detail:)) -> storage.Defect(detail)
    jobs.InvalidJob -> storage.Defect("the queue refused the job of a notice")
    jobs.KeyReused -> storage.Defect("the queue has this job already")
  }
}
