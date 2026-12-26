//// The triggers of a person in the public API (ADR-0094): make one, see them
//// and their runs, pause, resume and remove. Each belongs to the person who
//// made it, and nobody else sees it.

import audit
import gleam/bool
import gleam/dynamic/decode
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/time/timestamp
import hub/access
import hub/context.{type Context}
import hub/key_answers
import hub/keys_api
import hub/record
import hub/reply
import hub/run_delivery
import hub/trigger_body
import hub/trigger_loop
import people.{type Person}
import rights
import storage
import trigger_events
import triggers
import wisp.{type Request, type Response}

pub fn index(
  _request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  let answer = {
    use away <- result.try(keys_api.works_while_away(context, person))
    use found <- result.map(
      triggers.of_person(context.db, person.id)
      |> result.map_error(key_answers.not_stored),
    )
    reply.ok(
      [
        #("works_while_away", json.bool(away)),
        #("triggers", json.array(found, view)),
      ],
      200,
    )
  }
  key_answers.either(answer)
}

pub fn create(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  use body <- key_answers.body(request, trigger_body.decoder())
  let trigger_body.Body(
    name:,
    prompt:,
    team:,
    conversation:,
    script:,
    at:,
    cron:,
    zone:,
    event:,
    report:,
  ) = body
  let report = triggers.report_named(report)
  case
    trigger_body.plan(at, cron, zone, event),
    report,
    event,
    context.event_secret
  {
    Error(trigger_body.NoPlan(code)), _, _, _ -> reply.problem(code, 422)
    Ok(_), Error(_), _, _ -> reply.problem("invalid_report", 422)
    Ok(_), _, Some(_), None -> reply.problem("events_off", 409)
    Ok(plan), Ok(report), _, _ -> {
      let draft =
        triggers.draft(team, name, prompt, conversation, plan, script, report)
      let made = {
        use Nil <- result.try(may_report(context, person, report))
        use Nil <- result.try(has_sandbox(context, script))
        use Nil <- result.try(may_use(context, person, team))
        use Nil <- result.try(is_there(context, person, team, conversation))
        let #(now, _) =
          timestamp.system_time()
          |> timestamp.to_unix_seconds_and_nanoseconds
        use id <- result.map(
          triggers.create(context.db, person_id: person.id, draft:, now:)
          |> result.map_error(not_created),
        )
        log(context, person, id, "trigger.create")
        reply.ok(made_view(context, id, plan), 200)
      }
      key_answers.either(made)
    }
  }
}

/// The id, and for events where to send them and the secret, which only this
/// answer holds.
fn made_view(
  context: Context,
  id: String,
  plan: triggers.Plan,
) -> List(#(String, Json)) {
  let of_events = case triggers.checked_by(plan), context.event_secret {
    Some(_), Some(master) -> [
      #("path", json.string("/hooks/" <> id)),
      #("secret", json.string(trigger_events.secret(master, id))),
    ]
    _, _ -> []
  }
  [#("id", json.string(id)), ..of_events]
}

fn may_use(
  context: Context,
  person: Person,
  team: Option(String),
) -> Result(Nil, Response) {
  case team {
    None -> Ok(Nil)
    Some(team) -> {
      use Nil <- result.try(
        context.conversations.may_use(person.id, "team/" <> team)
        |> result.map_error(missing(_, "unknown_team")),
      )
      use <- bool.guard(
        access.sandbox(context) == None,
        Error(reply.problem("no_sandbox", 409)),
      )
      Ok(Nil)
    }
  }
}

fn may_report(
  context: Context,
  person: Person,
  report: triggers.Report,
) -> Result(Nil, Response) {
  run_delivery.ready(context, person.id, report)
  |> result.map_error(fn(reason) {
    case reason {
      run_delivery.NotReady(code) -> reply.problem(code, 409)
      run_delivery.NotRead -> reply.problem("try_again", 503)
    }
  })
}

/// A script runs in a sandbox.
fn has_sandbox(
  context: Context,
  script: Option(String),
) -> Result(Nil, Response) {
  case script, access.sandbox(context) {
    Some(_), None -> Error(reply.problem("no_sandbox", 409))
    Some(_), Some(_) | None, Some(_) | None, None -> Ok(Nil)
  }
}

fn is_there(
  context: Context,
  person: Person,
  team: Option(String),
  conversation: Option(String),
) -> Result(Nil, Response) {
  case conversation {
    None -> Ok(Nil)
    Some(name) ->
      trigger_loop.heard_in(context, person.id, team, name)
      |> result.replace(Nil)
      |> result.map_error(missing(_, "unknown_session"))
  }
}

fn missing(refusal: rights.Refusal, code: String) -> Response {
  case refusal {
    rights.TryAgain -> reply.problem("try_again", 503)
    rights.NotFound | rights.Denied | rights.Invalid(..) ->
      reply.problem(code, 404)
    rights.TeamExists
    | rights.RoleChanged
    | rights.LastAdministrator
    | rights.AdministratorExists
    | rights.Failed(..) -> reply.defect("trigger: " <> code)
  }
}

fn not_created(reason: triggers.NotCreated) -> Response {
  case reason {
    triggers.TooMany -> reply.problem("too_many_triggers", 409)
    triggers.NotStored(failure) -> key_answers.not_stored(failure)
    triggers.Invalid(invalid) -> reply.problem(triggers.code(invalid), 422)
  }
}

/// A repeat changes nothing.
pub fn remove(
  _request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use id <- keys_api.only(values)
  triggers.remove(context.db, person_id: person.id, id:)
  |> done(context, person, id, "trigger.remove")
}

pub fn pause(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use id <- keys_api.only(values)
  use paused <- key_answers.body(request, decode.at(["paused"], decode.bool))
  case paused {
    True ->
      triggers.pause(context.db, person_id: person.id, id:)
      |> done(context, person, id, "trigger.pause")
    False -> {
      let #(now, _) =
        timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
      case triggers.resume(context.db, person_id: person.id, id:, now:) {
        Ok(Nil) -> done(Ok(True), context, person, id, "trigger.resume")
        Error(triggers.Unknown) -> unknown()
        Error(triggers.NothingToStart) -> reply.problem("never_starts", 409)
        Error(triggers.NotWritten(failure)) -> key_answers.not_stored(failure)
      }
    }
  }
}

pub fn runs(
  _request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use id <- keys_api.only(values)
  let answer = {
    use found <- result.try(
      triggers.of_person(context.db, person.id)
      |> result.map_error(key_answers.not_stored),
    )
    use <- bool.guard(
      !list.any(found, fn(trigger) { trigger.id == id }),
      Error(unknown()),
    )
    use past <- result.map(
      triggers.history(context.db, person_id: person.id, id:)
      |> result.map_error(key_answers.not_stored),
    )
    reply.ok([#("runs", json.array(past, run_view))], 200)
  }
  key_answers.either(answer)
}

fn done(
  outcome: Result(Bool, storage.Failure),
  context: Context,
  person: Person,
  id: String,
  name: String,
) -> Response {
  case outcome {
    Ok(True) -> {
      log(context, person, id, name)
      wisp.no_content()
    }
    Ok(False) -> unknown()
    Error(failure) -> key_answers.not_stored(failure)
  }
}

fn unknown() -> Response {
  reply.problem("unknown_trigger", 404)
}

fn log(context: Context, person: Person, id: String, name: String) -> Nil {
  record.keep(
    context,
    record.action(
      audit.Person(person.id),
      None,
      name,
      "trigger/" <> id,
      audit.Allowed,
    ),
  )
}

fn view(trigger: triggers.Trigger) -> Json {
  let plan = case triggers.expression(trigger.plan) {
    Some(#(cron, zone)) -> [
      #("cron", json.string(cron)),
      #("zone", json.string(zone)),
    ]
    None -> []
  }
  let event = case triggers.checked_by(trigger.plan) {
    Some(#(check, header)) -> [
      #(
        "event",
        json.object([
          #("check", json.string(check)),
          #("header", json.string(header)),
          #("path", json.string("/hooks/" <> trigger.id)),
          ..only_view(trigger.plan)
        ]),
      ),
    ]
    None -> []
  }
  json.object(
    list.flatten([
      [
        #("id", json.string(trigger.id)),
        #("name", json.string(trigger.name)),
        #("prompt", json.string(trigger.prompt)),
        #("team", json.nullable(trigger.team, json.string)),
        #("conversation", json.nullable(trigger.conversation, json.string)),
        #("next_at", json.nullable(trigger.next_at, key_answers.time)),
        #("paused", json.bool(trigger.paused)),
        #("script", json.nullable(trigger.script, json.string)),
        #("report", json.string(triggers.report_name(trigger.report))),
      ],
      plan,
      event,
    ]),
  )
}

fn only_view(plan: triggers.Plan) -> List(#(String, Json)) {
  case triggers.narrowed_to(plan) {
    Some(#(field, values)) -> [
      #(
        "only",
        json.object([
          #("field", json.string(field)),
          #("values", json.array(values, json.string)),
        ]),
      ),
    ]
    None -> []
  }
}

fn run_view(run: triggers.Run) -> Json {
  let outcome = case run.outcome {
    None -> [#("state", json.string("due"))]
    Some(triggers.Sent(conversation:)) -> [
      #("state", json.string("sent")),
      #("conversation", json.string(conversation)),
    ]
    Some(triggers.Refused(note:)) -> [
      #("state", json.string("refused")),
      #("note", json.string(note)),
    ]
  }
  let delivery = case run.delivery {
    None -> []
    Some(triggers.Pending(note: "")) -> delivered("waiting", [])
    Some(triggers.Pending(note:)) ->
      delivered("waiting", [#("delivery_note", json.string(note))])
    Some(triggers.Delivered) -> delivered("delivered", [])
    Some(triggers.Silent) -> delivered("quiet", [])
    Some(triggers.Failed(note:)) ->
      delivered("failed", [#("delivery_note", json.string(note))])
  }
  json.object(
    list.flatten([
      [#("planned_at", key_answers.time(run.planned_at))],
      outcome,
      delivery,
    ]),
  )
}

fn delivered(
  state: String,
  note: List(#(String, Json)),
) -> List(#(String, Json)) {
  [#("delivery", json.string(state)), ..note]
}
