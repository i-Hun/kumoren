//// A call that a person allows first (ADR-0051): ask, look up or let it be sent
//// once. No transaction spans the call of the receiver.

import approvals
import audit
import gleam/bit_array
import gleam/bool
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/access
import hub/claimed_meter
import hub/context.{type Context}
import hub/gateway
import hub/named_approvers
import hub/record
import hub/reply
import hub/send_record
import hub/send_reply
import identity
import pog
import sessions
import storage
import usage
import wisp.{type Response}

const denied_text = "not sent: the person denied this call"

const expired_text = "not sent: the deadline of the question passed"

const cancelled_text = "not sent: the question was taken back"

const rights_text = "not sent: the right to do this is gone"

const budget_text = "not sent: the budget is used up"

const no_approver_text = "not sent: no one person may allow all of these calls"

/// What the model reads when it uses the id of another call.
pub const reused_text =
  "not sent: this call was made before with other arguments. Make a new call"

const hidden_text =
  "not sent: the text holds invisible or direction-changing characters, and the person could not see what they allow"

/// A call of a tool that reaches the outside. `arguments` are what the yes is
/// for, letter by letter.
pub type Call {
  Call(
    grant: identity.Grant,
    /// The id of the model.
    id: String,
    tool: String,
    /// The text that the person sees.
    arguments: String,
  )
}

/// Bytes of the id: it is a key of the send record.
const id_limit = 256

/// 1 to 256 bytes without the zero character. Models choose these ids.
pub fn valid_id(id: String) -> Bool {
  id != ""
  && bit_array.byte_size(<<id:utf8>>) <= id_limit
  && !string.contains(id, "\u{0000}")
}

/// A question that the person said yes to. The yes is not used up yet.
pub type Allowed {
  Allowed(request_id: String, person: String)
}

/// Why the yes was not used up: the engine lost the turn, or the approval does
/// not permit it.
pub type Failure {
  Claim(sessions.Refusal)
  Stored(approvals.Refusal)
}

/// What the person sees of a call.
pub type View {
  ShowsAll
  HidesPart
}

/// Of a call with these arguments.
pub fn view(arguments: String) -> View {
  case gateway.hides(arguments) {
    True -> HidesPart
    False -> ShowsAll
  }
}

/// Runs `send` when the person allows the call, or answers without it.
pub fn run(
  context: Context,
  call: Call,
  view view: View,
  send send: fn(Allowed) -> Response,
) -> Response {
  use <- recorded(context, call)
  use <- bool.lazy_guard(view == HidesPart, fn() {
    refuse(context, call, "hidden_characters", hidden_text)
  })
  use person <- may_work(context, call.grant)
  ask(context, call, person, send)
}

/// Uses up the yes and writes the record of the send. Stop cannot pass between
/// the lock of the claim and the record. Only after this the call may be sent,
/// once.
pub fn begin(
  context: Context,
  call: Call,
  allowed: Allowed,
) -> Result(Nil, Failure) {
  let turn_id = call.grant.turn_id
  use tx <- storage.transaction(context.db, fn(failure) {
    Stored(send_record.unavailable(failure))
  })
  use _ <- result.try(
    sessions.lock_claim(
      tx,
      call.grant.session_id,
      turn_id,
      call.grant.claim_number,
    )
    |> result.map_error(Claim),
  )
  use _ <- result.try(use_up(tx, call, allowed) |> result.map_error(Stored))
  entry(call, allowed, "send.started", audit.Allowed)
  |> audit.record_action(tx, _)
  |> result.map_error(fn(failure) { Stored(send_record.unavailable(failure)) })
}

/// Uses up the yes of a call that was not sent with it, so that nothing can send
/// it later. Stop may pass meanwhile: nothing is sent here. An error says that
/// the yes is used, or that nobody can tell now.
pub fn close(
  context: Context,
  call: Call,
  allowed: Allowed,
  text: String,
) -> Result(Nil, approvals.Refusal) {
  let turn_id = call.grant.turn_id
  use tx <- storage.transaction(context.db, send_record.unavailable)
  use _ <- result.try(use_up(tx, call, allowed))
  use _ <- result.try(approvals.store_result(tx, turn_id, call.id, text))
  entry(call, allowed, "send.refused", audit.Denied)
  |> audit.record_action(tx, _)
  |> result.map_error(send_record.unavailable)
}

fn use_up(
  tx: pog.Connection,
  call: Call,
  allowed: Allowed,
) -> Result(Nil, approvals.Refusal) {
  approvals.use_for_send(
    tx,
    allowed.request_id,
    call.grant.turn_id,
    call.id,
    call.tool,
    call.arguments,
  )
}

/// What became of a call that was sent: its result, or `None` when nobody knows.
pub fn finish(
  context: Context,
  call: Call,
  allowed: Allowed,
  outcome: Option(String),
) -> Response {
  let entry = entry(call, allowed, "send.finished", _)
  case outcome {
    None -> {
      record.keep(context, entry(audit.Unconfirmed))
      send_reply.unknown()
    }
    Some(text) -> {
      let stored =
        send_record.store_result(
          context,
          call.grant.turn_id,
          call.id,
          text,
          entry(audit.Done),
        )
      case stored {
        Ok(Nil) -> Nil
        Error(refusal) ->
          wisp.log_error("send result not saved: " <> string.inspect(refusal))
      }
      send_reply.done(text)
    }
  }
}

fn entry(
  call: Call,
  allowed: Allowed,
  name: String,
  outcome: audit.Outcome,
) -> audit.Action {
  send_record.entry(
    call.grant.turn_id,
    allowed.request_id,
    allowed.person,
    name,
    outcome,
  )
}

/// The refusal as an answer to the engine.
pub fn failed(failure: Failure) -> Response {
  case failure {
    Claim(refusal) -> reply.refuse(refusal)
    Stored(refusal) -> reply.approvals_failed(refusal)
  }
}

/// The answer to a call whose yes `begin` could not use.
pub fn not_begun(context: Context, call: Call, failure: Failure) -> Response {
  let stored = fn(refusal) { failure == Stored(refusal) }
  use <- bool.lazy_guard(stored(approvals.AlreadyUsed), fn() {
    use <- recorded(context, call)
    reply.defect("a used yes without a send record")
  })
  use <- bool.guard(stored(approvals.Expired), send_reply.done(expired_text))
  failed(failure)
}

/// Nothing was sent. The model reads `text`, and the action log gets the fixed
/// code `reason`.
pub fn refuse(
  context: Context,
  call: Call,
  reason: String,
  text: String,
) -> Response {
  send_record.refused(context, call.grant, call.id, reason)
  send_reply.done(text)
}

fn read(
  result: Result(a, approvals.Refusal),
  next: fn(a) -> Response,
) -> Response {
  case result {
    Ok(value) -> next(value)
    Error(refusal) -> failed(Stored(refusal))
  }
}

/// Whether a person has to be asked about a call, or was asked.
pub type Question {
  Asked
  NotAsked
}

/// Whether a person was asked about this call. The id of another call gives an
/// answer without `next`.
pub fn asked(
  context: Context,
  call: Call,
  next: fn(Question) -> Response,
) -> Response {
  let id = send_record.request_id(call.grant.turn_id, call.id)
  use question <- read(approvals.find_question(context.db, id))
  case question {
    None -> next(NotAsked)
    Some(question)
      if question.tool == call.tool && question.arguments == call.arguments
    -> next(Asked)
    Some(_) -> refuse(context, call, "reused_call_id", reused_text)
  }
}

/// A record is the answer. Without one nothing was sent yet.
pub fn recorded(
  context: Context,
  call: Call,
  otherwise: fn() -> Response,
) -> Response {
  use record <- read(approvals.find_send(
    context.db,
    call.grant.turn_id,
    call.id,
  ))
  case record {
    Some(approvals.Send(result: Some(result))) -> send_reply.done(result)
    Some(approvals.Send(result: None)) -> send_reply.unknown()
    None -> otherwise()
  }
}

/// Whether the person may still act. If not, the model reads that nothing was
/// sent.
pub fn may_work(
  context: Context,
  grant: identity.Grant,
  next: fn(String) -> Response,
) -> Response {
  case access.may_work(context, grant.session_id) {
    Ok(right) -> next(right.person)
    Error(access.NotActive) | Error(access.KeyEnded) ->
      send_reply.done(rights_text)
    Error(access.Unknown) -> reply.problem("try_again", 503)
  }
}

/// Asking again finds the same question and keeps its deadline.
fn ask(
  context: Context,
  call: Call,
  person: String,
  send: fn(Allowed) -> Response,
) -> Response {
  let id = send_record.request_id(call.grant.turn_id, call.id)
  let asked =
    named_approvers.ask(
      context,
      request_id: id,
      turn_id: call.grant.turn_id,
      tool: call.tool,
      arguments: call.arguments,
      person:,
    )
  case asked {
    Ok(Nil) -> answered(context, call, Allowed(id, person), send)
    Error(named_approvers.NoCommonApprover) ->
      refuse(context, call, "no_common_approver", no_approver_text)
    Error(named_approvers.Refused(refusal)) ->
      case refusal == approvals.RequestIdReused {
        True -> refuse(context, call, "reused_call_id", reused_text)
        False -> failed(Stored(refusal))
      }
  }
}

fn answered(
  context: Context,
  call: Call,
  allowed: Allowed,
  send: fn(Allowed) -> Response,
) -> Response {
  use question <- read(approvals.find_question(context.db, allowed.request_id))
  case option.map(question, fn(question) { question.state }) {
    Some(approvals.Open) -> send_reply.waiting()
    Some(approvals.Approved) -> {
      use <- within_budget(context, call)
      send(allowed)
    }
    Some(approvals.Denial) -> send_reply.done(denied_text)
    Some(approvals.Lapsed) -> send_reply.done(expired_text)
    Some(approvals.Withdrawn) -> send_reply.done(cancelled_text)
    // Another request used the yes since the record was looked up.
    Some(approvals.Used) -> {
      use <- recorded(context, call)
      reply.defect("a used yes without a send record")
    }
    None -> reply.defect("the question is gone")
  }
}

/// The installation budget and the limits of the person, their teams and key.
pub fn within_budget(
  context: Context,
  call: Call,
  next: fn() -> Response,
) -> Response {
  case claimed_meter.payers(context.db, call.grant.session_id) {
    Error(_) -> reply.problem("try_again", 503)
    Ok(payers) ->
      case
        usage.exhausted(
          context.db,
          account: context.account,
          period: context.period,
          shares: payers,
        )
      {
        Ok(False) -> next()
        Ok(True) -> refuse(context, call, "budget_exhausted", budget_text)
        Error(_) -> reply.problem("try_again", 503)
      }
  }
}
