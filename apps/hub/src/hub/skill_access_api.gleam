//// Who else may use a skill, in the public API.

import audit
import gleam/dynamic/decode
import gleam/json.{type Json}
import gleam/list
import gleam/option.{None}
import gleam/result
import gleam/time/calendar
import gleam/time/timestamp
import hub/context.{type Context}
import hub/record
import hub/reply
import hub/skill_replies
import hub/skills
import hub/team_roles
import people.{type Person}
import rights
import skill_hub
import wisp.{type Request, type Response}

/// Every change of the access, for whoever writes the skill.
pub fn list(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use skill, _ <- skill_replies.addressed(request, values)
  case skills.access(context, person.id, skill) {
    Error(stop) -> skill_replies.answer(Error(stop))
    Ok(changes) -> {
      // Whoever may share chooses among everybody, others see whom it has.
      let choosing =
        result.is_ok(skills.may(context, person.id, rights.Publish, skill.scope))
      case people_of(context, person, changes, choosing) {
        Error(_) -> reply.problem("try_again", 503)
        Ok(people) ->
          skill_replies.answer(
            Ok([
              #("changes", json.array(changes, change_json)),
              #("people", json.preprocessed_array(people)),
            ]),
          )
      }
    }
  }
}

/// The names of those who can be chosen, or of those who have the use of it.
/// Reading everybody is in the action log.
fn people_of(
  context: Context,
  person: Person,
  changes: List(skill_hub.AccessChange),
  choosing: Bool,
) -> Result(List(Json), people.Refusal) {
  use everybody <- result.map(people.everybody(context.people))
  case choosing {
    True ->
      record.keep(
        context,
        record.action(
          audit.Person(person.id),
          None,
          "people.read",
          "people",
          audit.Allowed,
        ),
      )
    False -> Nil
  }
  let named = list.map(changes, fn(change) { change.with })
  list.filter(everybody, fn(one) {
    let shared = list.contains(named, "personal/" <> one.person.id)
    shared
    || { choosing && one.status == people.Active && one.person.id != person.id }
  })
  |> list.map(fn(one) {
    json.object([
      #("id", json.string(one.person.id)),
      #("name", json.string(team_roles.label(one.person))),
    ])
  })
}

/// Gives a scope the use of the skill or takes it back. `seen` is the number
/// of the last change for this scope in the list, 0 when there is none.
pub fn change(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use skill, _ <- skill_replies.addressed(request, values)
  let wanted = {
    use with <- decode.field("with", decode.string)
    use given <- decode.field("given", decode.bool)
    use seen <- decode.field("seen", decode.int)
    let grant = case given {
      True -> skill_hub.given
      False -> skill_hub.not_given
    }
    decode.success(#(with, grant, seen))
  }
  use #(with, grant, seen) <- skill_replies.body(request, wanted)
  skills.share(context, person.id, skill, with, grant, seen)
  |> skill_replies.written
}

fn change_json(change: skill_hub.AccessChange) -> Json {
  json.object([
    #("with", json.string(change.with)),
    #("number", json.int(change.number)),
    #("given", json.bool(change.grant == skill_hub.given)),
    #("changed_by", json.string(change.changed_by)),
    #(
      "changed_at",
      json.string(timestamp.to_rfc3339(change.changed_at, calendar.utc_offset)),
    ),
  ])
}
