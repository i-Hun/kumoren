//// Settings apply to the turns that open after this change commits.

import api_keys
import gleam/dynamic/decode
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/claimed_meter
import hub/context.{type Context, Context}
import hub/key_session
import hub/person_answers
import hub/reply
import hub/written_agent
import people.{type Person}
import rights
import session_settings
import sessions
import skill_hub
import storage
import wisp.{type Request, type Response}

pub fn change(
  request: Request,
  context: Context,
  person: Person,
  session_id: String,
) -> Response {
  use body <- wisp.require_json(request)
  let decoder = {
    use model <- decode.optional_field(
      "model",
      None,
      decode.map(decode.string, Some),
    )
    // Omission leaves the choice alone. An explicit null clears it.
    use agent <- decode.optional_field(
      "agent",
      None,
      decode.map(decode.optional(decode.string), Some),
    )
    decode.success(#(model, agent))
  }
  case decode.run(body, decoder) {
    Error(_) | Ok(#(None, None)) -> reply.problem("invalid_body", 422)
    Ok(#(model, agent)) ->
      case save(context, person, session_id, model, agent) {
        Ok(Nil) -> reply.ok([], 200)
        Error(response) -> response
      }
  }
}

fn save(
  context: Context,
  person: Person,
  session_id: String,
  model: Option(String),
  agent: Option(Option(String)),
) -> Result(Nil, Response) {
  let available = context.model_names(context.model, context.additional_models)
  use tx <- storage.transaction(context.db, on_failure: failed)
  use Nil <- result.try(
    session_settings.change(tx, session_id, model, available)
    |> result.map_error(refused),
  )
  case agent {
    None -> Ok(Nil)
    Some(wanted) ->
      change_agent(Context(..context, db: tx), person, session_id, wanted)
  }
}

fn change_agent(
  context: Context,
  person: Person,
  session_id: String,
  wanted: Option(String),
) -> Result(Nil, Response) {
  use key <- result.try(
    api_keys.payer(context.db, session_id:)
    |> result.map_error(fn(trouble) {
      key_session.log(trouble)
      reply.problem("try_again", 503)
    }),
  )
  use Nil <- result.try(case key {
    None -> Ok(Nil)
    Some(_) -> {
      use chosen <- result.try(
        written_agent.of_conversation(context, session_id)
        |> result.map_error(agent_refused),
      )
      case chosen == wanted {
        True -> Ok(Nil)
        False -> Error(reply.problem("other_agent", 409))
      }
    }
  })
  use agent <- result.try(case wanted {
    None -> Ok(None)
    Some(name) -> {
      use right <- result.try(
        claimed_meter.session_right(
          rights.in_transaction(context.db),
          session_id,
        )
        |> person_answers.logged_rights
        |> result.map_error(fn(_) { reply.problem("try_again", 503) }),
      )
      use address <- result.map(
        written_agent.may_choose(context, person.id, right.team, name)
        |> result.map_error(agent_refused),
      )
      Some(#(address.scope, address.name))
    }
  })
  skill_hub.replace_agent(context.db, conversation: session_id, agent:)
  |> result.map_error(written_agent.refused)
  |> result.map_error(agent_refused)
}

fn agent_refused(stop: written_agent.Stop) -> Response {
  case stop {
    written_agent.NotThere -> reply.problem("unknown_agent", 404)
    written_agent.Unknown -> reply.problem("try_again", 503)
  }
}

fn refused(reason: session_settings.Refusal) -> Response {
  case reason {
    session_settings.UnknownSession -> reply.refuse(sessions.UnknownSession)
    session_settings.TurnRunning -> reply.problem("turn_running", 409)
    session_settings.ModelUnavailable -> reply.refuse(sessions.ModelUnavailable)
    session_settings.Failed(failure) -> failed(failure)
  }
}

fn failed(failure: storage.Failure) -> Response {
  case failure {
    storage.Unavailable -> reply.problem("try_again", 503)
    storage.Constraint(name) -> reply.defect("settings: " <> name)
    storage.Defect(detail) -> reply.defect("settings: " <> detail)
  }
}
