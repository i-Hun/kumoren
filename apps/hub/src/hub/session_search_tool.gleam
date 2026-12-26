//// A search is for the person speaking to their own agent. A program, a
//// task on a team board and a scheduled run must not borrow that right.

import api_keys
import gleam/bool
import gleam/option.{None, Some}
import gleam/result
import hub/access
import hub/context.{type Context}
import hub/held_call.{type Call}
import hub/key_session
import hub/reply
import hub/send_reply
import hub/session_search
import hub/split_guard
import hub/turn_access
import session_activity
import wisp.{type Response}

pub const tool = "session_search"

/// Checked at claim and again on every call. A trigger can send a correction
/// into a turn that started as an ordinary conversation.
pub fn offered(
  context: Context,
  session_id: String,
  turn_id: String,
  written: Bool,
) -> Result(List(String), access.Obstacle) {
  use <- bool.guard(written || context.reports != [], Ok([]))
  use payer <- result.try(
    api_keys.payer(context.db, session_id:)
    |> result.map_error(fn(trouble) {
      key_session.log(trouble)
      access.Unknown
    }),
  )
  use <- bool.guard(payer != None, Ok([]))
  use interactive <- result.try(
    session_activity.interactive(context.db, turn_id)
    |> result.replace_error(access.Unknown),
  )
  use <- bool.guard(!interactive, Ok([]))
  use part <- result.map(
    split_guard.part_of(context, session_id, turn_id)
    |> result.replace_error(access.Unknown),
  )
  case part {
    Some(_) -> []
    None -> [tool]
  }
}

pub fn run(context: Context, call: Call, denied: fn() -> Response) -> Response {
  let grant = call.grant
  use right <- turn_access.require_claim(context, grant)
  case
    offered(
      context,
      grant.session_id,
      grant.turn_id,
      grant.written_agent != None,
    )
  {
    Error(_) -> reply.problem("try_again", 503)
    Ok([]) -> denied()
    Ok([_, ..]) ->
      case session_search.for_agent(context, right, call.arguments) {
        Ok(matches) -> send_reply.done(matches)
        Error(session_search.InvalidQuery) ->
          reply.problem("invalid_query", 422)
        Error(session_search.Unavailable) -> reply.problem("try_again", 503)
      }
  }
}
