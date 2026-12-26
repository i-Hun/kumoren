//// The questions that wait for a person in the conversations of others, because
//// a rule names them for the tool (ADR-0113). Their own are on the cards of
//// their conversations.

import approval_rules.{type Waiting}
import approvals
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/approval_api
import hub/context.{type Context}
import hub/named_approvers
import hub/reply
import people.{type Person}
import wisp.{type Request, type Response}

/// What waits for the caller: the call as it would be made, and for whom.
pub fn index(
  _request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  let found = {
    use waiting <- result.try(
      approval_rules.waiting_for(context.db, person.id)
      |> result.map_error(named_approvers.refusal),
    )
    list.try_map(waiting, shown(context, person, _))
    |> result.map(option.values)
  }
  case found {
    Ok(shown) -> reply.ok([#("approvals", json.preprocessed_array(shown))], 200)
    Error(refusal) -> reply.approvals_failed(refusal)
  }
}

/// Nothing for a question of their own conversation.
fn shown(
  context: Context,
  person: Person,
  waiting: Waiting,
) -> Result(Option(Json), approvals.Refusal) {
  use #(owner, _) <- result.try(approval_api.owner_of(context, waiting.turn_id))
  case owner == person.id {
    True -> Ok(None)
    False -> {
      use question <- result.try(
        approvals.find_question(context.db, waiting.request_id)
        |> result.try(option.to_result(_, approvals.UnknownRequest)),
      )
      use earlier <- result.try(approval_api.earlier(context, question))
      use names <- result.map(
        named_approvers.names(context, [owner])
        |> result.replace_error(approvals.TryAgain),
      )
      Some(
        json.object([
          #("id", json.string(waiting.request_id)),
          #("tool", json.string(waiting.tool)),
          #("title", json.string(approval_api.title(question))),
          #("arguments", json.string(waiting.arguments)),
          #("action_digest", json.string(waiting.action_digest)),
          #("expires_at", json.string(waiting.expires_at)),
          #(
            "earlier_outcome_unknown",
            json.bool(earlier == approval_api.OutcomeUnknown),
          ),
          #("asked_for", json.string(string_of(names))),
        ]),
      )
    }
  }
}

fn string_of(names: List(String)) -> String {
  case names {
    [name, ..] -> name
    [] -> ""
  }
}

/// The answer of a named approver. To anybody else the question does not exist.
pub fn answer(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  case values {
    [id] ->
      case asked(context, person, id) {
        Error(refusal) -> reply.approvals_failed(refusal)
        Ok(None) -> reply.problem("unknown_approval", 404)
        Ok(Some(to)) -> approval_api.answer(request, context, to)
      }
    _ -> wisp.not_found()
  }
}

fn asked(
  context: Context,
  person: Person,
  id: String,
) -> Result(Option(approval_api.Answer), approvals.Refusal) {
  use approvers <- result.try(
    approval_rules.asked_of(context.db, id)
    |> result.map_error(named_approvers.refusal),
  )
  use question <- result.try(approvals.find_question(context.db, id))
  case list.contains(approvers, person.id), question {
    True, Some(question) -> {
      use #(_, session_id) <- result.map(approval_api.owner_of(
        context,
        question.turn_id,
      ))
      Some(approval_api.Answer(person.id, session_id, question.turn_id, id))
    }
    _, _ -> Ok(None)
  }
}
