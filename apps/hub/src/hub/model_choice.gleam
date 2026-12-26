//// Only the name kept by the session can select provider settings. Resolve it
//// afresh on each hub: a token can outlive a change of the catalogue.

import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/context.{type Context, Context}
import hub/model_setting
import hub/reply
import hub/stored_model
import identity
import models
import sessions
import usage
import wisp.{type Response}

/// A pending turn needs a proven choice, including after an upgrade.
pub fn at_claim(
  context: Context,
  session_id: String,
  unavailable: fn(String) -> Response,
  next: fn(Context) -> Response,
) -> Response {
  case stored_model.read(context.db, session_id) {
    Error(refusal) -> reply.refuse(refusal)
    Ok(None) -> unavailable("model_unavailable")
    Ok(Some(name)) ->
      case scoped(context, name) {
        Some(selected) -> next(selected)
        None -> unavailable("model_unavailable")
      }
  }
}

/// The signed grant must still agree with the conversation. No engine input
/// participates in the lookup, including for summaries and image uploads.
pub fn require(
  context: Context,
  grant: identity.Grant,
  next: fn(Context) -> Response,
) -> Response {
  case stored_model.read(context.db, grant.session_id) {
    Error(refusal) -> reply.refuse(refusal)
    Ok(Some(name)) if name == grant.model ->
      case scoped(context, name) {
        Some(selected) -> next(selected)
        None -> fail(context, grant)
      }
    Ok(None) -> fail(context, grant)
    Ok(Some(_)) -> reply.problem("model_not_allowed", 403)
  }
}

/// Only a configured spare needs a reservation lookup before replay.
pub fn spare(
  context: Context,
  id: String,
  owner: String,
  billed: String,
) -> Result(Option(models.Spare), models.Refusal) {
  // A split executor's receipts belong to its lead, not to its own turn.
  use <- bool.guard(owner != billed, Ok(None))
  case model_setting.spare_for(context.additional_models, context.model) {
    None -> Ok(None)
    Some(model) -> {
      use reserved <- result.map(
        usage.has_reservation(context.db, models.spare_id(id))
        |> result.replace_error(models.MeterUnavailable),
      )
      Some(models.spare(
        model.route,
        model.provider,
        model.retry,
        model.input_tokens,
        model.turn_limit_micro,
        model.turn_request_limit,
        reserved,
      ))
    }
  }
}

fn fail(context: Context, grant: identity.Grant) -> Response {
  case
    sessions.fail_turn(
      context.turns,
      turn_id: grant.turn_id,
      claim_number: grant.claim_number,
      code: "model_unavailable",
    )
  {
    Ok(_) -> reply.refuse(sessions.ModelUnavailable)
    Error(refusal) -> reply.refuse(refusal)
  }
}

fn scoped(context: Context, name: String) -> Option(Context) {
  case name == context.model {
    True -> Some(context)
    False -> {
      use model <- option.map(
        list.find(context.additional_models, fn(model) { model.model == name })
        |> option.from_result,
      )
      Context(
        ..context,
        model: name,
        model_profile: model.model_profile,
        route: model.route,
        provider: option.map(context.provider, fn(_) { model.provider }),
        input_tokens: model.input_tokens,
        retry: model.retry,
        turn_limit_micro: model.turn_limit_micro,
        turn_request_limit: model.turn_request_limit,
      )
    }
  }
}
