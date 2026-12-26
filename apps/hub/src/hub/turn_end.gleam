//// The end of a turn, as its engine reports it: an answer, a failure or a stop.

import gleam/dynamic/decode
import gleam/json
import gleam/result
import hub/answer
import hub/answer_note
import hub/context.{type Context}
import hub/goal_check
import hub/reply
import hub/turn_access
import identity
import mcp_hub
import sessions
import wisp.{type Request, type Response}

/// `sessions` decides whether a repeat is the same answer.
pub fn finish(request: Request, context: Context, turn_id: String) -> Response {
  use grant <- turn_access.require_turn(request, context, turn_id)
  use _ <- turn_access.require_key(request)
  use body <- wisp.require_json(request)
  let decoder = {
    use text <- decode.field("answer", decode.string)
    use private_draft <- decode.field("private_draft", decode.string)
    use check <- goal_check.reported()
    decode.success(#(text, private_draft, check))
  }
  case decode.run(body, decoder) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(#(sent, private_draft, check)) -> {
      use <- goal_check.keep(context, grant, check)
      answered(context, grant, turn_id, sent, private_draft)
    }
  }
}

fn answered(
  context: Context,
  grant: identity.Grant,
  turn_id: String,
  sent: String,
  private_draft: String,
) -> Response {
  case grant.agent == "personal" {
    True ->
      case answer.personal(sent) {
        Error(_) -> reply.problem("invalid_answer", 422)
        Ok(text) -> {
          let stored =
            json.object([#("text", json.string(text))]) |> json.to_string
          complete(context, grant, stored, private_draft)
        }
      }
    False ->
      case checked(sent) {
        Error(_) -> reply.problem("invalid_answer", 422)
        Ok(#(text, citations)) ->
          case
            mcp_hub.verify_citations(context.documents, turn_id:, citations:)
          {
            Error(refusal) -> reply.refused_document(refusal)
            Ok(Nil) -> complete(context, grant, text, private_draft)
          }
      }
  }
}

/// The text to store and the citations of exactly that text.
fn checked(
  sent: String,
) -> Result(#(String, List(mcp_hub.Citation)), answer.AnswerError) {
  use text <- result.try(answer.normalize(sent))
  use citations <- result.map(answer.citations(text))
  #(text, citations)
}

/// The one place that stores a final answer.
fn complete(
  context: Context,
  grant: identity.Grant,
  text: String,
  private_draft: String,
) -> Response {
  case answer_note.lines(context.db, grant.turn_id) {
    Error(response) -> response
    Ok(notes) ->
      case answer_note.disclosure(context, grant.turn_id, grant.model) {
        Error(response) -> response
        Ok(model) ->
          store(
            context,
            grant,
            answer_note.store(text, model, notes),
            private_draft,
          )
      }
  }
}

fn store(
  context: Context,
  grant: identity.Grant,
  text: String,
  private_draft: String,
) -> Response {
  case
    sessions.complete_turn(
      context.turns,
      turn_id: grant.turn_id,
      claim_number: grant.claim_number,
      answer: text,
      private_draft:,
    )
  {
    Ok(sessions.Completed) -> finished("done", reply.Applied)
    Ok(sessions.CompletedBefore) -> finished("done", reply.Replayed)
    Ok(sessions.SteeringPending) -> reply.problem("steering_pending", 409)
    Error(refusal) -> reply.refuse(refusal)
  }
}

/// The engine gives the turn up with a code. A repeat with the same code is no
/// error.
pub fn fail(request: Request, context: Context, turn_id: String) -> Response {
  use grant <- turn_access.require_turn(request, context, turn_id)
  use _ <- turn_access.require_key(request)
  use body <- wisp.require_json(request)
  case decode.run(body, decode.at(["code"], decode.string)) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(code) ->
      case
        sessions.fail_turn(
          context.turns,
          turn_id:,
          claim_number: grant.claim_number,
          code:,
        )
      {
        Ok(sessions.TurnFailed) -> finished("failed", reply.Applied)
        Ok(sessions.TurnFailedBefore) -> finished("failed", reply.Replayed)
        Error(refusal) -> reply.refuse(refusal)
      }
  }
}

/// The engine stopped the work of a turn that a person stopped.
pub fn stopped(
  request: Request,
  context: Context,
  turn_id: String,
) -> Response {
  use grant <- turn_access.require_turn(request, context, turn_id)
  use _ <- turn_access.require_key(request)
  case
    sessions.confirm_stop(
      context.turns,
      turn_id:,
      claim_number: grant.claim_number,
    )
  {
    Ok(sessions.StopConfirmed) -> finished("stopped", reply.Applied)
    Ok(sessions.StopConfirmedBefore) -> finished("stopped", reply.Replayed)
    Error(refusal) -> reply.refuse(refusal)
  }
}

fn finished(state: String, effect: reply.Effect) -> Response {
  reply.ok([#("state", json.string(state)), reply.replayed(effect)], 200)
}
