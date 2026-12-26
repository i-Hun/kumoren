//// What a program with a key may do (ADR-0065): ask the one agent of its key, in
//// conversations that belong to the key. For its owner such a conversation is
//// one of their own, under a longer name, and the owner alone answers what the
//// agent asks there. A key of a team has no owner who could, so the leads of the
//// team do.

import api_keys.{type Key}
import audit
import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/access
import hub/access_record
import hub/api_caller.{type Caller, Browser, Program, TokenHolder}
import hub/context.{type Context}
import hub/conversation_api.{type Agent, type Operation, type Reach}
import hub/key_opening
import hub/key_owner
import hub/key_session
import hub/person_answers
import hub/record
import hub/reply
import people.{type Person}
import rights
import sessions
import wisp.{type Request, type Response}

/// Serves an operation of a conversation, for a program with the full name of
/// the conversation as its first value.
pub fn converse(
  request: Request,
  context: Context,
  caller: Caller,
  agent: Agent,
  reach: Reach,
  serve: Operation,
  values: List(String),
) -> Response {
  case caller {
    TokenHolder | Browser(..) -> {
      let person = api_caller.person(caller)
      use acting <- as_lead(context, person, agent, values)
      let answer = serve(request, context, acting, agent, values)
      case reach == conversation_api.PersonOnly && answer.status == 200 {
        True -> answered(context, person, acting, values)
        False -> Nil
      }
      answer
    }
    Program(person:, key:) -> {
      let serve = serve(request, context, person, agent, _)
      // The agent of another team, or none of a team, does not exist for it.
      use <- bool.lazy_guard(agent != agent_of(key), fn() {
        reply.refuse(sessions.UnknownSession)
      })
      case reach, values {
        conversation_api.InPlace, [name, ..rest] ->
          serve([api_keys.conversation(key, name), ..rest])
        conversation_api.Opening, [name, ..rest] -> {
          use name, _, _ <- key_opening.opening(
            context,
            person,
            key,
            agent,
            name,
          )
          serve([name, ..rest])
        }
        conversation_api.PersonOnly, _
        | conversation_api.InPlace, []
        | conversation_api.Opening, []
        ->
          api_caller.key_denied(context, "api", "not_for_keys")
          |> api_caller.answer
      }
    }
  }
}

/// A lead of the team goes into a conversation of its key as the key itself.
/// `next` gets who acts: everybody else, an administrator too, is themself and
/// finds nothing there.
fn as_lead(
  context: Context,
  person: Person,
  agent: Agent,
  values: List(String),
  next: fn(Person) -> Response,
) -> Response {
  let named = case agent, values {
    conversation_api.Team(team), [name, ..] ->
      api_keys.key_of_conversation(name)
      |> result.map(fn(key_id) { #(team, name, key_id) })
      |> option.from_result
    conversation_api.Team(_), [] | conversation_api.Personal, _ -> None
  }
  let acting = {
    use #(team, name, key_id) <- given(named, or: person)
    use service <- result.try(led(context, person, key_id))
    case service {
      Some(#(service, of)) if of == team -> {
        // Only the program begins one: the key would not pay for another.
        use begun <- result.try(begun(context, service, team, name))
        use <- bool.guard(!begun, Ok(None))
        recorded(context, person, service) |> result.replace(Some(service))
      }
      Some(_) | None -> Ok(Some(person))
    }
  }
  case acting {
    Ok(Some(acting)) -> next(acting)
    Ok(None) -> reply.refuse(sessions.UnknownSession)
    Error(_) -> reply.problem("try_again", 503)
  }
}

fn given(
  named: Option(named),
  or person: Person,
  next next: fn(named) -> Result(Option(Person), access.Undecided),
) -> Result(Option(Person), access.Undecided) {
  case named {
    Some(named) -> next(named)
    None -> Ok(Some(person))
  }
}

/// Whether the program of this principal has begun the conversation.
fn begun(
  context: Context,
  service: Person,
  team: String,
  name: String,
) -> Result(Bool, access.Undecided) {
  case context.conversations.find_team(service.id, team, name) {
    Ok(session_id) ->
      api_keys.payer(context.db, session_id:)
      |> result.map(option.is_some)
      |> result.map_error(no_key)
    Error(refusal) ->
      case refusal {
        rights.NotFound | rights.Invalid(_) -> Ok(False)
        rights.Denied
        | rights.TeamExists
        | rights.RoleChanged
        | rights.LastAdministrator
        | rights.AdministratorExists
        | rights.TryAgain
        | rights.Failed(_) -> Error(no_right(refusal))
      }
  }
}

fn no_key(trouble: api_keys.Trouble) -> access.Undecided {
  key_session.log(trouble)
  access.KeyNotRead(trouble)
}

fn no_right(refusal: rights.Refusal) -> access.Undecided {
  person_answers.log_rights(refusal)
  access.RightsNotRead(refusal)
}

/// The principal of a key and its team, when this person leads the team now.
fn led(
  context: Context,
  person: Person,
  key_id: String,
) -> Result(Option(#(Person, String)), access.Undecided) {
  use found <- result.try(
    api_keys.find(context.db, key_id:) |> result.map_error(no_key),
  )
  case found {
    Some(#(api_keys.Key(owner: api_keys.Team(team), ..) as key, _)) ->
      case
        rights.check(
          rights.postgres(context.db),
          person: person.id,
          action: rights.Publish,
          scope: "team/" <> team,
        )
      {
        Ok(Nil) -> Ok(Some(#(key_owner.service(key), team)))
        Error(rights.NotFound) | Error(rights.Denied) -> Ok(None)
        Error(rights.Invalid(_) as refusal)
        | Error(rights.TeamExists as refusal)
        | Error(rights.RoleChanged as refusal)
        | Error(rights.LastAdministrator as refusal)
        | Error(rights.AdministratorExists as refusal)
        | Error(rights.TryAgain as refusal)
        | Error(rights.Failed(_) as refusal) -> Error(no_right(refusal))
      }
    Some(#(api_keys.Key(owner: api_keys.Person(_), ..), _)) | None -> Ok(None)
  }
}

/// The other entries name the principal, so this one says which person it was.
/// Without it a lead gets nothing.
pub fn recorded(
  context: Context,
  person: Person,
  acting: Person,
) -> Result(Nil, access.Undecided) {
  use <- bool.guard(person.id == acting.id, Ok(Nil))
  context.record(by_lead(person, acting, "key.led", "key/" <> acting.subject))
  |> access_record.logged
  |> result.map_error(access.NotRecorded)
}

/// The operation has just found the id at the end of the path, so it is one that
/// the hub made.
fn answered(
  context: Context,
  person: Person,
  acting: Person,
  values: List(String),
) -> Nil {
  case list.last(values) {
    Ok(id) if person.id != acting.id ->
      record.keep(context, by_lead(person, acting, "key.answered", id))
    Ok(_) | Error(Nil) -> Nil
  }
}

fn by_lead(
  person: Person,
  acting: Person,
  name: String,
  target: String,
) -> audit.Action {
  record.action(
    audit.Person(person.id),
    Some(acting.id),
    name,
    target,
    audit.Allowed,
  )
}

/// The only agent that a key may ask.
pub fn agent_of(key: Key) -> Agent {
  case key.team {
    None -> conversation_api.Personal
    Some(team) -> conversation_api.Team(team)
  }
}

/// Who reads a turn in this session. `None`: a program, and the turn is in no
/// conversation of its key. An `Error` says that nobody knows now.
pub fn reader(
  context: Context,
  caller: Caller,
  session_id: Option(String),
) -> Result(Option(Person), access.Undecided) {
  use payer <- result.try(case session_id {
    None -> Ok(None)
    Some(session_id) ->
      api_keys.payer(context.db, session_id:)
      |> result.map(option.map(_, fn(payer) { payer.key_id }))
      |> result.map_error(no_key)
  })
  case caller, payer {
    Program(person:, key:), Some(id) if id == key.id -> Ok(Some(person))
    Program(..), _ -> Ok(None)
    TokenHolder, None | Browser(..), None -> Ok(Some(api_caller.person(caller)))
    TokenHolder, Some(key_id) | Browser(..), Some(key_id) -> {
      let person = api_caller.person(caller)
      use service <- result.map(led(context, person, key_id))
      case service {
        Some(#(service, _)) -> Some(service)
        None -> Some(person)
      }
    }
  }
}
