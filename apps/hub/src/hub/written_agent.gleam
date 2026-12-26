//// An agent that people wrote in the Skill Hub, at work in a conversation
//// (ADR-0059): who may choose it, which version answers in a turn, and what it
//// names. It gives no right: whatever it names is still checked for the person
//// of the conversation.

import api_keys
import audit
import gleam/bool
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/order
import gleam/result
import gleam/string
import gleam/time/timestamp.{type Timestamp}
import hub/access
import hub/context.{type Context}
import hub/key_session
import hub/reply
import hub/skills.{type Address, Address, Rights, Skill}
import identity
import pog
import registry
import rights.{type SessionRight}
import sessions
import skill_hub.{type Agent}
import storage
import wisp.{type Response}

/// The kind of the event that says which version answers in a turn.
pub const kind = "agent.version"

/// Why there is no agent.
pub type Stop {
  /// Gone, or not for this person: both look the same.
  NotThere
  /// Nobody knows now.
  Unknown
}

/// The agent of one turn. `version` is `scope/name:number`, as in the token.
pub type Answering {
  Answering(name: String, version: String, agent: Agent)
}

/// Checks the agent that a message names, as `scope/name`. `next` gets what
/// writes it down for the conversation, or nothing when there is nothing to
/// write.
pub fn choose(
  context: Context,
  session_id: String,
  wanted: Option(String),
  next: fn(Option(fn(pog.Connection) -> Result(Nil, sessions.Refusal))) ->
    Response,
) -> Response {
  case wanted {
    None -> next(None)
    Some(wanted) ->
      case named(context, session_id, wanted) {
        Ok(New(agent)) -> next(Some(keep(_, session_id, agent)))
        Ok(Same) -> next(None)
        Ok(Other) -> reply.problem("other_agent", 409)
        Error(NotThere) -> reply.problem("unknown_agent", 404)
        Error(Unknown) -> reply.problem("try_again", 503)
      }
  }
}

type Choice {
  /// The conversation had no choice yet.
  New(agent: Address)
  Same
  Other
}

/// The agent of this name is looked for only when there was no choice: the same
/// message may come again after the agent is gone. In a conversation of a
/// program the key has chosen, also when it names no agent (ADR-0065). The key
/// is asked for first, because both are written at once.
fn named(
  context: Context,
  session_id: String,
  wanted: String,
) -> Result(Choice, Stop) {
  use wanted <- result.try(address(context, wanted))
  use key <- result.try(
    api_keys.payer(context.db, session_id:)
    |> result.map_error(fn(trouble) {
      key_session.log(trouble)
      Unknown
    }),
  )
  use chosen <- result.try(chosen(context, session_id))
  case chosen, key {
    Some(#(agent, _)), _ if agent == wanted -> Ok(Same)
    Some(_), _ | None, Some(_) -> Ok(Other)
    None, None ->
      in_use(context, session_id, wanted) |> result.replace(New(wanted))
  }
}

fn address(context: Context, wanted: String) -> Result(Address, Stop) {
  // An installation that compares reports has no other agent.
  use <- bool.guard(context.reports != [], Error(NotThere))
  use #(scope, name) <- result.map(
    split_last(wanted, "/") |> option.to_result(NotThere),
  )
  Address(scope, name)
}

fn keep(
  tx: pog.Connection,
  session_id: String,
  agent: Address,
) -> Result(Nil, sessions.Refusal) {
  let Address(scope:, name:) = agent
  case
    skill_hub.choose_agent(tx, conversation: session_id, scope:, name:)
    |> result.map_error(refused)
  {
    Ok(True) -> Ok(Nil)
    // Another message was faster. The next try hears which agent it chose.
    Ok(False) | Error(NotThere) | Error(Unknown) -> Error(sessions.TryAgain)
  }
}

fn chosen(
  context: Context,
  session_id: String,
) -> Result(Option(#(Address, Timestamp)), Stop) {
  skill_hub.chosen_agents(context.db, [session_id])
  |> result.map(fn(found) {
    dict.get(found, session_id)
    |> option.from_result
    |> option.map(fn(agent) {
      #(Address(agent.scope, agent.name), agent.chosen_at)
    })
  })
  |> result.map_error(refused)
}

/// The agent that people chose for this conversation, as `scope/name`.
pub fn of_conversation(
  context: Context,
  session_id: String,
) -> Result(Option(String), Stop) {
  chosen(context, session_id)
  |> result.map(
    option.map(_, fn(found) {
      let #(agent, _) = found
      agent.scope <> "/" <> agent.name
    }),
  )
}

/// Resolve `scope/name` only if this person may use the agent in their own
/// conversation or one of a team, given as a scope.
pub fn may_choose(
  context: Context,
  person_id: String,
  team: Option(String),
  wanted: String,
) -> Result(Address, Stop) {
  use agent <- result.try(address(context, wanted))
  published(context, person_id, team, agent) |> result.replace(agent)
}

/// The version in use, when the person of the conversation may use the agent.
fn published(
  context: Context,
  owner: String,
  team: Option(String),
  agent: Address,
) -> Result(skill_hub.Skill, Stop) {
  use found <- result.try(
    skills.read_working(context, owner, team, agent)
    |> result.map_error(fn(stop) {
      case stop {
        Skill(refusal) -> skill_refused(refusal)
        Rights(rights.NotFound) | Rights(rights.Denied) -> NotThere
        Rights(rights.TryAgain) -> Unknown
        Rights(rights.Invalid(_))
        | Rights(rights.TeamExists)
        | Rights(rights.RoleChanged)
        | Rights(rights.LastAdministrator)
        | Rights(rights.AdministratorExists)
        | Rights(rights.Failed(_)) -> broken(string.inspect(stop))
      }
    }),
  )
  case found.agent {
    True -> Ok(found)
    False -> Error(NotThere)
  }
}

/// The written agent of a turn that an engine claimed, or nothing when the
/// agent that everybody has answers. The person must still be allowed to use it.
///
/// The first claim takes the version in use and writes it into the journal of
/// the turn, so a later claim goes on with the same one.
pub fn at_claim(
  context: Context,
  right: SessionRight,
  session_id: String,
  turn_id: String,
  claim_number: Int,
) -> Result(Option(Answering), Stop) {
  use <- bool.guard(context.reports != [], Ok(None))
  use chosen <- result.try(chosen(context, session_id))
  case chosen {
    None -> Ok(None)
    Some(#(agent, since)) -> {
      let current = published(context, right.person, right.team, agent)
      use version <- result.try({
        use tx <- storage.transaction(context.db, on_failure: failed)
        use _ <- result.try(
          sessions.lock_claim(tx, session_id, turn_id, claim_number)
          |> result.replace_error(Unknown),
        )
        use events <- result.try(
          audit.events(tx, turn_id) |> result.map_error(failed),
        )
        use <- bool.guard(opened_before(events, since), Ok(None))
        use current <- result.try(current)
        case recorded(events) {
          Some(version) -> Ok(Some(version))
          None ->
            audit.record(tx, event(turn_id, agent, current))
            |> result.replace(Some(current.version))
            |> result.map_error(failed)
        }
      })
      case version {
        None -> Ok(None)
        Some(version) -> {
          use text <- result.map(load(context, agent, version))
          let number = int.to_string(version)
          let version = agent.scope <> "/" <> agent.name <> ":" <> number
          Some(Answering(name: agent.name, version:, agent: text))
        }
      }
    }
  }
}

/// A message can choose an agent while an earlier turn is running. An
/// explicit settings change between turns applies even to a blocked opening.
fn opened_before(events: List(audit.Recorded), since: Timestamp) -> Bool {
  case events {
    [opened, ..] -> timestamp.compare(opened.created_at, since) == order.Lt
    [] -> False
  }
}

fn recorded(events: List(audit.Recorded)) -> Option(Int) {
  list.find_map(events, fn(found) {
    use <- bool.guard(found.event.kind != kind, Error(Nil))
    case dict.get(found.event.facts, "version") {
      Ok(audit.Number(version)) -> Ok(version)
      Ok(audit.Code(_)) | Error(Nil) -> Error(Nil)
    }
  })
  |> option.from_result
}

fn event(
  turn_id: String,
  agent: Address,
  text: skill_hub.Skill,
) -> audit.Event {
  let facts = [
    #("scope", audit.Code(agent.scope)),
    #("name", audit.Code(agent.name)),
    #("version", audit.Number(text.version)),
    #("sha256", audit.Code(text.sha256)),
  ]
  audit.Event(turn_id:, kind:, facts: dict.from_list(facts))
}

/// The written agent that the token of a turn names, or nothing. The text of a
/// version in use never changes.
pub fn of(
  context: Context,
  grant: identity.Grant,
) -> Result(Option(Agent), Stop) {
  case grant.written_agent {
    None -> Ok(None)
    Some(named) -> version(context, named) |> result.map(Some)
  }
}

/// The agent of a version named as `scope/name:number`.
pub fn version(context: Context, named: String) -> Result(Agent, Stop) {
  let parts = {
    use #(agent, number) <- option.then(split_last(named, ":"))
    use #(scope, name) <- option.then(split_last(agent, "/"))
    use number <- option.map(int.parse(number) |> option.from_result)
    #(Address(scope, name), number)
  }
  use #(agent, number) <- result.try(option.to_result(parts, NotThere))
  load(context, agent, number)
}

/// The version in use of the agent `scope/name`, when the person of the
/// conversation may use it.
pub fn usable(
  context: Context,
  session_id: String,
  wanted: String,
) -> Result(Agent, Stop) {
  use #(scope, name) <- result.try(
    split_last(wanted, "/") |> option.to_result(NotThere),
  )
  let agent = Address(scope, name)
  use found <- result.try(in_use(context, session_id, agent))
  load(context, agent, found.version)
}

fn in_use(
  context: Context,
  session_id: String,
  agent: Address,
) -> Result(skill_hub.Skill, Stop) {
  use right <- result.try(
    access.right_of(context, session_id) |> result.replace_error(Unknown),
  )
  published(context, right.person, right.team, agent)
}

fn load(context: Context, agent: Address, version: Int) -> Result(Agent, Stop) {
  use found <- result.try(
    skill_hub.inspect(
      skill_hub.postgres(context.db),
      scopes: [agent.scope],
      scope: agent.scope,
      name: agent.name,
      version:,
    )
    |> result.map_error(skill_refused),
  )
  case skill_hub.agent(found.files) {
    Some(agent) -> Ok(agent)
    None -> {
      // The hub has a tool less than when it was published, for example.
      wisp.log_error("written agent: the check refuses a version in use")
      Error(NotThere)
    }
  }
}

/// What stands before and after the last `separator`.
fn split_last(text: String, separator: String) -> Option(#(String, String)) {
  case list.reverse(string.split(text, separator)) {
    [last, first, ..more] ->
      Some(#(string.join(list.reverse([first, ..more]), separator), last))
    _ -> None
  }
}

/// A failure to read or write the choice of agent.
pub fn refused(refusal: registry.Refusal) -> Stop {
  case refusal {
    registry.NotFound | registry.Invalid(_) -> NotThere
    registry.TryAgain -> Unknown
    registry.DraftExists(_)
    | registry.VersionNotNext(_)
    | registry.ReviewBusy(_)
    | registry.WrongState(_)
    | registry.TextChanged
    | registry.LabelMoved
    | registry.Failed(_) -> broken(string.inspect(refusal))
  }
}

fn skill_refused(refusal: skill_hub.Refusal) -> Stop {
  case refusal {
    skill_hub.Refused(refusal) -> refused(refusal)
    skill_hub.NeverChecked -> NotThere
    skill_hub.CheckFailed(_)
    | skill_hub.AccessChanged
    | skill_hub.ProposalIdReused
    | skill_hub.AlreadyDecided -> broken(string.inspect(refusal))
  }
}

fn failed(failure: storage.Failure) -> Stop {
  case failure {
    storage.Unavailable -> Unknown
    storage.Constraint(_) | storage.Defect(_) -> broken(string.inspect(failure))
  }
}

fn broken(detail: String) -> Stop {
  wisp.log_error("written agent: " <> detail)
  Unknown
}
