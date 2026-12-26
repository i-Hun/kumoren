//// Public entry of the triggers: work that starts at a time or on an event of
//// another program, without a person at that moment (ADR-0094). Other packages
//// use `trigger_wakes` for commands and `trigger_erasure` for erasure. The
//// hub sends the messages.

import gleam/bit_array
import gleam/crypto
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import pog
import storage
import triggers/calendar/postgres as clock
import triggers/create/handler as creating
import triggers/create/postgres as create_postgres
import triggers/domain
import triggers/fire/handler as firing
import triggers/fire/postgres as fire_postgres
import triggers/manage/postgres as manage
import triggers/manage/resume as resuming
import triggers/runs/postgres as runs

pub const prompt_limit = domain.prompt_limit

pub const script_limit = domain.script_limit

pub const per_person = domain.per_person

pub type Plan =
  domain.Plan

pub const once = domain.Once

pub const cron = domain.Cron

pub const event = domain.Event

pub type Only =
  domain.Only

pub const only = domain.Only

/// Where the result of a run goes besides its conversation: nowhere (`kept`),
/// to the chat of the person, or there unless there is nothing to report.
pub type Report =
  domain.Report

pub const kept = domain.Kept

pub const chat = domain.Chat

pub const chat_if_news = domain.ChatIfNews

pub const report_name = domain.report_name

pub const report_named = domain.report_named

pub type Reported =
  runs.Reported

/// What became of the message of a run to the chat.
pub type Delivery {
  /// Not there yet; `note` says why when a send did not work.
  Pending(note: String)
  Delivered
  /// The agent had nothing to report.
  Silent
  /// It will not get there, for a fixed code.
  Failed(note: String)
}

pub type Check =
  domain.Check

pub const standard = domain.Standard

pub const signed = domain.Signed

pub const token = domain.Token

pub type Draft =
  domain.Draft

pub const draft = domain.Draft

pub type Invalid =
  domain.Invalid

pub const invalid_name = domain.InvalidName

pub const invalid_prompt = domain.InvalidPrompt

pub const invalid_expression = domain.InvalidExpression

pub const unknown_zone = domain.UnknownZone

pub const never_starts = domain.NeverStarts

pub const invalid_filter = domain.InvalidFilter

/// The code of what is wrong with a draft.
pub fn code(invalid: Invalid) -> String {
  case invalid {
    domain.InvalidName -> "invalid_name"
    domain.InvalidPrompt -> "invalid_prompt"
    domain.InvalidExpression -> "invalid_expression"
    domain.UnknownZone -> "unknown_zone"
    domain.NeverStarts -> "never_starts"
    domain.InvalidHeader -> "invalid_header"
    domain.InvalidScript -> "invalid_script"
    domain.InvalidFilter -> "invalid_filter"
  }
}

pub type Trigger =
  manage.Stored

pub type Waiting =
  runs.Waiting

/// How a run ended.
pub type Outcome {
  Sent(conversation: String)
  /// A fixed code.
  Refused(note: String)
}

pub type Run {
  /// None while it waits to be sent. `delivery` is none when the result stays
  /// in its conversation.
  Run(planned_at: Int, outcome: Option(Outcome), delivery: Option(Delivery))
}

/// The expression and the zone of a plan that comes again; none of a single time.
pub fn expression(plan: Plan) -> Option(#(String, String)) {
  case plan {
    domain.Cron(expression:, zone:) -> Some(#(expression, zone))
    domain.Once(_) | domain.Event(..) -> None
  }
}

/// How the events of a plan are checked, and in which header; none of a time.
pub fn checked_by(plan: Plan) -> Option(#(String, String)) {
  case plan {
    domain.Event(check:, ..) ->
      case check {
        domain.Standard -> Some(#("standard", "webhook-signature"))
        domain.Signed(header:) -> Some(#("signed", header))
        domain.Token(header:) -> Some(#("token", header))
      }
    domain.Once(_) | domain.Cron(..) -> None
  }
}

/// The field and the values that a plan of events is narrowed to, if it is.
pub fn narrowed_to(plan: Plan) -> Option(#(String, List(String))) {
  case plan {
    domain.Event(only: Some(domain.Only(field:, values:)), ..) ->
      Some(#(field, values))
    domain.Event(only: None, ..) | domain.Once(_) | domain.Cron(..) -> None
  }
}

/// Why no trigger was made.
pub type NotCreated {
  Invalid(Invalid)
  /// The person has `per_person` that can still start.
  TooMany
  NotStored(storage.Failure)
}

/// Why a trigger did not go on.
pub type NotResumed {
  Unknown
  /// The expression or the zone gives no time any more.
  NothingToStart
  NotWritten(storage.Failure)
}

/// Makes a trigger and returns its id. `now` is in seconds since 1970.
pub fn create(
  db: pog.Connection,
  person_id person_id: String,
  draft draft: Draft,
  now now: Int,
) -> Result(String, NotCreated) {
  let id =
    crypto.strong_random_bytes(16)
    |> bit_array.base16_encode
    |> string.lowercase
  create_as(db, id:, person_id:, draft:, now:)
}

/// Like `create`, with an id of the caller: the same call again adds nothing.
pub fn create_as(
  db: pog.Connection,
  id id: String,
  person_id person_id: String,
  draft draft: Draft,
  now now: Int,
) -> Result(String, NotCreated) {
  use tx <- storage.transaction(db, on_failure: NotStored)
  creating.handle(
    create_postgres.store(tx),
    clock.calendar(tx),
    id:,
    person_id:,
    draft:,
    now:,
  )
  |> result.replace(id)
  |> result.map_error(not_created)
}

/// What `create` would say about the draft, without making anything.
pub fn check(
  db: pog.Connection,
  draft: Draft,
  now now: Int,
) -> Result(Nil, NotCreated) {
  creating.planned(clock.calendar(db), draft, now:)
  |> result.replace(Nil)
  |> result.map_error(not_created)
}

fn not_created(reason: creating.NotCreated(storage.Failure)) -> NotCreated {
  case reason {
    creating.Invalid(invalid) -> Invalid(invalid)
    creating.TooMany -> TooMany
    creating.NotStored(failure) -> NotStored(failure)
  }
}

/// The triggers of a person, the newest first.
pub fn of_person(
  db: pog.Connection,
  person_id: String,
) -> Result(List(Trigger), storage.Failure) {
  manage.list(db, person_id, "")
}

/// False when the person has no such trigger. A repeat changes nothing.
pub fn remove(
  db: pog.Connection,
  person_id person_id: String,
  id id: String,
) -> Result(Bool, storage.Failure) {
  manage.remove(db, person_id, id)
}

/// Also drops the runs that were not sent yet.
pub fn pause(
  db: pog.Connection,
  person_id person_id: String,
  id id: String,
) -> Result(Bool, storage.Failure) {
  manage.pause(db, person_id, id)
}

/// Goes on from the first time after `now`. A single time that passed while it
/// was paused starts now.
pub fn resume(
  db: pog.Connection,
  person_id person_id: String,
  id id: String,
  now now: Int,
) -> Result(Nil, NotResumed) {
  use tx <- storage.transaction(db, on_failure: NotWritten)
  resuming.handle(tx, clock.calendar(tx), person_id, id, now:)
  |> result.map_error(fn(reason) {
    case reason {
      resuming.Unknown -> Unknown
      resuming.NothingToStart -> NothingToStart
      resuming.NotWritten(failure) -> NotWritten(failure)
    }
  })
}

/// Pauses every trigger of everybody, for a restored database. Returns how many
/// were running.
pub fn pause_every(db: pog.Connection) -> Result(Int, storage.Failure) {
  use tx <- storage.transaction(db, on_failure: fn(failure) { failure })
  manage.pause_every(tx)
}

/// Turns each due trigger into one run. Safe to call in several hubs at once.
pub fn fire(db: pog.Connection, now now: Int) -> Result(Int, storage.Failure) {
  use tx <- storage.transaction(db, on_failure: fn(failure) { failure })
  firing.handle(fire_postgres.store(tx), clock.calendar(tx), now:)
}

/// The runs that wait to be sent. Whoever sends one says how it ended; one that
/// stays is given again.
pub fn waiting(db: pog.Connection) -> Result(List(Waiting), storage.Failure) {
  runs.waiting(db)
}

/// `delivery` says what became of the message to the chat so far. What `deliver`
/// wrote before stays.
pub fn end(
  db: pog.Connection,
  run: Waiting,
  outcome: Outcome,
  delivery: Option(Delivery),
) -> Result(Nil, storage.Failure) {
  let #(state, note, conversation) = case outcome {
    Sent(conversation:) -> #("sent", "", conversation)
    Refused(note:) -> #("refused", note, "")
  }
  let #(delivered, why) =
    option.map(delivery, stored) |> option.unwrap(#("", ""))
  runs.end(
    db,
    run.trigger_id,
    run.slot,
    state,
    note,
    conversation,
    delivered,
    why,
  )
}

/// Says what became of the message of a run.
pub fn deliver(
  db: pog.Connection,
  trigger_id trigger_id: String,
  slot slot: Int,
  delivery delivery: Delivery,
) -> Result(Nil, storage.Failure) {
  let #(state, note) = stored(delivery)
  runs.set_delivery(db, trigger_id, slot, state, note)
}

/// A send that did not work, for this code. Returns for how many seconds sends
/// of this run have not worked.
pub const failing = runs.failing

/// Name, report and team of a trigger, also of one that was removed.
pub const reported = runs.reported

fn stored(delivery: Delivery) -> #(String, String) {
  case delivery {
    Pending(note:) -> #("waiting", note)
    Delivered -> #("delivered", "")
    Silent -> #("quiet", "")
    Failed(note:) -> #("failed", note)
  }
}

/// Before the message of a run with a script: trigger, slot, session, message.
pub const bind = runs.bind

/// The request key of one run, also on a repeated send.
pub const message_key = runs.message_key

/// Each run's request (key and text) with its script.
pub const scripts = runs.scripts

/// The newest runs of a trigger of this person.
pub fn history(
  db: pog.Connection,
  person_id person_id: String,
  id id: String,
) -> Result(List(Run), storage.Failure) {
  use rows <- result.map(runs.history(db, person_id, id))
  use row <- list.map(rows)
  let outcome = case row.state {
    "sent" -> Some(Sent(row.conversation))
    "refused" -> Some(Refused(row.note))
    _ -> None
  }
  let delivery = case row.delivery {
    "waiting" -> Some(Pending(row.delivery_note))
    "delivered" -> Some(Delivered)
    "quiet" -> Some(Silent)
    "failed" -> Some(Failed(row.delivery_note))
    _ -> None
  }
  Run(planned_at: row.planned_at, outcome:, delivery:)
}

/// Forgets the runs that ended longer ago than this.
pub const drop_old = runs.drop_old
