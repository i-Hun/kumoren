//// The tool `schedule` of a turn: the agent of a person lists, makes and
//// removes their triggers that start at a time (ADR-0094). A change waits for
//// a yes where something from outside reached the conversation, or where the
//// level of the installation asks. Events are not made here: their secret
//// would stay in the conversation.

import api_keys
import audit
import gleam/bool
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import hub/access
import hub/autonomy.{type Undo}
import hub/context.{type Context}
import hub/gateway
import hub/held_call.{type Allowed, type Call, Asked, NotAsked}
import hub/key_session
import hub/memory_consent
import hub/outside
import hub/record
import hub/reply
import hub/run_delivery
import hub/schedule_text
import hub/send_reply
import hub/trigger_body
import hub/turn_access
import triggers
import wisp.{type Response}

pub const tool = memory_consent.schedule_tool

const shape_text =
  "not done: the arguments must be an object with \"action\": \"list\", \"add\" or \"remove\", and the strings of that action"

const hidden_text =
  "not done: the call holds invisible or direction-changing characters, and nobody could see what is kept"

/// What a change gave.
type Done {
  Answered(text: String)
  /// The outcome may be unknown. The same call may be sent again.
  NoAnswer(detail: String)
}

type Wanted {
  Wanted(
    action: String,
    id: Option(String),
    name: Option(String),
    prompt: Option(String),
    at: Option(String),
    cron: Option(String),
    zone: Option(String),
    here: Option(Bool),
    script: Option(String),
    report: Option(String),
  )
}

/// Only the own agent of a person, in a conversation that no key of a program
/// pays, and none where reports are compared.
pub fn offered(
  context: Context,
  session_id: String,
  team: Option(String),
) -> Result(List(String), access.Obstacle) {
  case context.reports, team {
    [_, ..], _ | [], Some(_) -> Ok([])
    [], None ->
      case api_keys.payer(context.db, session_id:) {
        Ok(None) -> Ok([tool])
        Ok(Some(_)) -> Ok([])
        Error(trouble) -> {
          key_session.log(trouble)
          Error(access.Unknown)
        }
      }
  }
}

/// Runs a call that the grant of the turn has.
pub fn run(context: Context, call: Call) -> Response {
  use right <- turn_access.require_claim(context, call.grant)
  let person = right.person
  case json.parse(call.arguments, arguments()) {
    Error(_) -> send_reply.done(shape_text)
    Ok(wanted) ->
      case wanted.action, wanted.id {
        "list", _ -> answer(listed(context, person))
        "add", _ -> add(context, person, call, wanted)
        "remove", Some(id) ->
          changed(context, call, autonomy.CannotBeTakenBack, fn() {
            remove(context, person, id)
          })
        _, _ -> send_reply.done(shape_text)
      }
  }
}

fn arguments() -> decode.Decoder(Wanted) {
  let text = fn(name, next) {
    decode.optional_field(name, None, decode.optional(decode.string), next)
  }
  use action <- decode.field("action", decode.string)
  use id <- text("id")
  use name <- text("name")
  use prompt <- text("prompt")
  use at <- text("at")
  use cron <- text("cron")
  use zone <- text("zone")
  use here <- decode.optional_field("here", None, decode.optional(decode.bool))
  use script <- text("script")
  use report <- text("report")
  decode.success(Wanted(
    action:,
    id:,
    name:,
    prompt:,
    at:,
    cron:,
    zone:,
    here:,
    script:,
    report:,
  ))
}

fn now() -> Int {
  let #(seconds, _) =
    timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
  seconds
}

fn listed(context: Context, person: String) -> Done {
  case triggers.of_person(context.db, person) {
    Error(failure) -> NoAnswer(string.inspect(failure))
    Ok(found) -> {
      let at =
        timestamp.to_rfc3339(timestamp.system_time(), calendar.utc_offset)
      Answered(
        ["It is now " <> at <> ".", ..list.map(found, schedule_text.line)]
        |> string.join("\n"),
      )
    }
  }
}

/// Nobody is asked about a schedule that cannot be kept.
fn add(
  context: Context,
  person: String,
  call: Call,
  wanted: Wanted,
) -> Response {
  let conversation = case wanted.here == Some(True) {
    True -> here(context, person, call.grant.session_id) |> result.map(Some)
    False -> Ok(None)
  }
  let plan = trigger_body.plan(wanted.at, wanted.cron, wanted.zone, None)
  let boxed = case wanted.script, access.sandbox(context) {
    Some(_), None -> False
    Some(_), Some(_) | None, Some(_) | None, None -> True
  }
  case conversation, plan {
    Error(NotNamed), Ok(_) | Error(NotNamed), Error(trigger_body.NoPlan(_)) ->
      reply.problem("try_again", 503)
    Ok(_), Error(trigger_body.NoPlan(code)) -> refused(code)
    Ok(conversation), Ok(plan) -> {
      use <- bool.lazy_guard(!boxed, fn() { refused("no_sandbox") })
      let named = option.unwrap(wanted.report, "kept")
      use report <- reporting(context, person, named)
      let draft =
        triggers.draft(
          None,
          option.unwrap(wanted.name, ""),
          option.unwrap(wanted.prompt, ""),
          conversation,
          plan,
          wanted.script,
          report,
        )
      case triggers.check(context.db, draft, now: now()) {
        Error(triggers.Invalid(invalid)) -> refused(triggers.code(invalid))
        Error(triggers.TooMany) -> refused("too_many_triggers")
        Error(triggers.NotStored(failure)) ->
          answer(NoAnswer(string.inspect(failure)))
        Ok(Nil) ->
          changed(context, call, autonomy.CanBeTakenBack, fn() {
            make(context, person, call, draft)
          })
      }
    }
  }
}

/// Goes on with a report that the person can get.
fn reporting(
  context: Context,
  person: String,
  name: String,
  next: fn(triggers.Report) -> Response,
) -> Response {
  case triggers.report_named(name) {
    Error(_) -> refused("invalid_report")
    Ok(report) ->
      case run_delivery.ready(context, person, report) {
        Ok(Nil) -> next(report)
        Error(run_delivery.NotReady(code)) -> refused(code)
        Error(run_delivery.NotRead) -> reply.problem("try_again", 503)
      }
  }
}

fn refused(code: String) -> Response {
  send_reply.done("not scheduled: " <> code)
}

/// The name of the conversation was not read.
type NotNamed {
  NotNamed
}

/// The name of the conversation of this session.
fn here(
  context: Context,
  person: String,
  session_id: String,
) -> Result(String, NotNamed) {
  case access.is_local(person) {
    True -> Ok(session_id)
    False -> {
      use owned <- result.try(
        context.conversations.of_person(person)
        |> result.replace_error(NotNamed),
      )
      list.find(owned, fn(one) { one.0 == session_id })
      |> result.map(fn(one) { one.1 })
      |> result.replace_error(NotNamed)
    }
  }
}

/// The turn and the call give the id, so the same call again adds nothing.
fn make(
  context: Context,
  person: String,
  call: Call,
  draft: triggers.Draft,
) -> Done {
  let id = schedule_text.id(call.grant.turn_id, call.id)
  case
    triggers.create_as(context.db, id:, person_id: person, draft:, now: now())
  {
    Ok(id) -> {
      log(context, person, id, "trigger.create")
      Answered("scheduled, id: " <> id)
    }
    Error(triggers.Invalid(invalid)) ->
      Answered("not scheduled: " <> triggers.code(invalid))
    Error(triggers.TooMany) -> Answered("not scheduled: too_many_triggers")
    Error(triggers.NotStored(failure)) -> NoAnswer(string.inspect(failure))
  }
}

fn remove(context: Context, person: String, id: String) -> Done {
  case triggers.remove(context.db, person_id: person, id:) {
    Ok(True) -> {
      log(context, person, id, "trigger.remove")
      Answered("removed")
    }
    Ok(False) -> Answered("not removed: there is no such schedule")
    Error(failure) -> NoAnswer(string.inspect(failure))
  }
}

fn log(context: Context, person: String, id: String, name: String) -> Nil {
  record.keep(
    context,
    record.action(
      audit.Person(person),
      None,
      name,
      "trigger/" <> id,
      audit.Allowed,
    ),
  )
}

fn answer(done: Done) -> Response {
  case done {
    Answered(text) -> send_reply.done(text)
    NoAnswer(detail:) -> {
      wisp.log_warning("schedule: " <> detail)
      reply.problem("try_again", 503)
    }
  }
}

/// At once in a clean conversation at a level that does not ask, else only when
/// the person allows it.
fn changed(
  context: Context,
  call: Call,
  undo: Undo,
  change: fn() -> Done,
) -> Response {
  use asked <- held_call.asked(context, call)
  let needs_yes = case asked, autonomy.asks(context.autonomy, undo:) {
    Asked, _ | NotAsked, True -> Ok(True)
    NotAsked, False -> outside.reached(context, call.grant.session_id)
  }
  case needs_yes {
    Error(unread) -> {
      wisp.log_warning("schedule: " <> outside.detail(unread))
      reply.problem("try_again", 503)
    }
    // As `held_call` refuses it where a person is asked.
    Ok(False) ->
      case gateway.hides(call.arguments) {
        True -> send_reply.done(hidden_text)
        False -> answer(change())
      }
    Ok(True) -> {
      use allowed <- held_call.run(
        context,
        call,
        view: held_call.view(call.arguments),
      )
      once_allowed(context, call, allowed, change)
    }
  }
}

/// The yes is used up first, as for `send`.
fn once_allowed(
  context: Context,
  call: Call,
  allowed: Allowed,
  change: fn() -> Done,
) -> Response {
  case held_call.begin(context, call, allowed) {
    Error(failure) -> held_call.not_begun(context, call, failure)
    Ok(Nil) ->
      held_call.finish(context, call, allowed, case change() {
        Answered(text) -> Some(text)
        NoAnswer(detail:) -> {
          wisp.log_error("schedule: " <> detail)
          None
        }
      })
  }
}
