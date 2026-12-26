//// The conversation route has checked ownership, including the key of a program.

import gleam/dynamic/decode
import gleam/int
import hub/context.{type Context}
import hub/reply
import people.{type Person}
import session_queue
import storage
import wisp.{type Request, type Response}

pub fn cancel(
  context: Context,
  _person: Person,
  session_id: String,
  values: List(String),
) -> Response {
  case values {
    [value] ->
      case int.parse(value) {
        Ok(sequence) ->
          answer(session_queue.cancel(context.db, session_id, sequence))
        Error(_) -> reply.problem("invalid_body", 422)
      }
    _ -> wisp.not_found()
  }
}

pub fn reorder(
  request: Request,
  context: Context,
  _person: Person,
  session_id: String,
) -> Response {
  use body <- wisp.require_json(request)
  case decode.run(body, decode.at(["sequences"], decode.list(decode.int))) {
    Ok(ids) -> answer(session_queue.reorder(context.db, session_id, ids))
    Error(_) -> reply.problem("invalid_body", 422)
  }
}

fn answer(result: Result(Nil, session_queue.Refusal)) -> Response {
  case result {
    Ok(Nil) -> reply.ok([], 200)
    Error(session_queue.InvalidQueue) -> reply.problem("invalid_body", 422)
    Error(session_queue.UnknownMessage) -> reply.problem("unknown_message", 404)
    Error(session_queue.MessageTaken) -> reply.problem("message_taken", 409)
    Error(session_queue.MixedQueue) -> reply.problem("queue_changed", 409)
    Error(session_queue.StoreFailed(storage.Unavailable)) ->
      reply.problem("try_again", 503)
    Error(session_queue.StoreFailed(storage.Constraint(name))) ->
      reply.defect("queue: " <> name)
    Error(session_queue.StoreFailed(storage.Defect(detail))) ->
      reply.defect("queue: " <> detail)
  }
}
