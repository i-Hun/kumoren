//// The route that gives an engine its next turn: which agent answers in it, and
//// the token with what it may use.
////
//// No transaction is open here: each call of a module ends its own before it
//// returns.

import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import hub/access
import hub/agent_powers
import hub/context.{type Context}
import hub/goal_check
import hub/mcp/tools_api
import hub/memory_tools
import hub/model_choice
import hub/model_profile
import hub/opening
import hub/own_instructions
import hub/reply
import hub/send
import hub/session_search_tool
import hub/split_guard
import hub/split_parts
import hub/split_rights
import hub/split_task
import hub/trigger_script
import hub/turn_access
import hub/wake_tool
import hub/wiki_tools
import hub/written_agent.{type Answering}
import identity
import mcp_hub
import models
import sessions
import wisp.{type Request, type Response}

/// Only a live retry may get a new signed token. A turn that began without a
/// sandbox gets none later, also when the installation has them by now.
pub fn claim(request: Request, context: Context) -> Response {
  use key <- turn_access.require_key(request)
  let claim =
    sessions.claim_turn(
      context.turns,
      claim_key: key,
      lease_seconds: context.claim_seconds,
      sandboxes: case access.sandbox(context) {
        Some(_) -> sessions.with_sandboxes
        None -> sessions.without_sandboxes
      },
    )
  case claim {
    Error(refusal) -> reply.refuse(refusal)
    Ok(sessions.NothingToClaim) -> wisp.response(204)
    Ok(sessions.Claimed(
      turn_id:,
      session_id:,
      question:,
      claim_number:,
      sandbox_name:,
    )) -> {
      let give_up = give_up(context, turn_id, claim_number, _)
      use context <- model_choice.at_claim(context, session_id, give_up)
      case access.may_start_work(context, session_id) {
        Error(access.Unknown) -> reply.problem("try_again", 503)
        Error(access.NotActive) -> give_up("person_not_active")
        Error(access.KeyEnded) -> give_up("key_ended")
        Ok(right) -> {
          use <- with_its_reports(context, turn_id, claim_number)
          // Without sandboxes, as with reports, the name is empty.
          let own = case context.reports {
            [_, ..] -> True
            [] -> access.is_own_sandbox(context, right, turn_id, sandbox_name)
          }
          case own {
            False -> give_up("no_own_sandbox")
            True ->
              case
                written_agent.at_claim(
                  context,
                  right,
                  session_id,
                  turn_id,
                  claim_number,
                )
              {
                Ok(written) ->
                  as_part(
                    context,
                    session_id,
                    right.team,
                    turn_id,
                    written,
                    give_up,
                    fn(splits) {
                      let instructions =
                        own_instructions.at_claim(
                          context,
                          right,
                          session_id,
                          turn_id,
                          claim_number,
                          written,
                        )
                      case
                        memory_tools.offered(context, session_id, right.team),
                        wake_tool.offered(
                          context,
                          session_id,
                          right,
                          sandbox_name,
                        ),
                        session_search_tool.offered(
                          context,
                          session_id,
                          turn_id,
                          option.is_some(written),
                        ),
                        instructions,
                        wiki_tools.offered(
                          context,
                          session_id,
                          right.person,
                          right.team,
                        )
                      {
                        Ok(memory),
                          Ok(schedule),
                          Ok(search),
                          Ok(instructions),
                          Ok(pages)
                        ->
                          grant(
                            context,
                            turn_id,
                            session_id,
                            claim_number,
                            question,
                            sandbox_name,
                            right.team,
                            written,
                            splits,
                            list.flatten([memory, schedule, search, pages]),
                            instructions,
                          )
                        _, _, _, _, _ -> reply.problem("try_again", 503)
                      }
                    },
                  )
                Error(written_agent.NotThere) -> give_up("agent_not_available")
                Error(written_agent.Unknown) -> reply.problem("try_again", 503)
              }
          }
        }
      }
    }
  }
}

/// An executor works only while its split is open, and never with more than the
/// lead (ADR-0080). `next` hears whether this turn may split.
fn as_part(
  context: Context,
  session_id: String,
  team: Option(String),
  turn_id: String,
  written: Option(Answering),
  give_up: fn(String) -> Response,
  next: fn(Bool) -> Response,
) -> Response {
  let again = fn() { reply.problem("try_again", 503) }
  case split_guard.split_of(context, session_id) {
    Error(split_guard.Unread) -> again()
    Ok(None) ->
      next(
        team != None
        && context.reports == []
        && option.is_some(access.sandbox(context)),
      )
    Ok(Some(_)) ->
      case split_guard.part_of(context, session_id, turn_id) {
        Error(split_guard.Unread) -> again()
        Ok(None) -> next(False)
        Ok(Some(split)) -> {
          let agent = option.map(written, fn(written) { written.agent })
          case split_guard.may_work(context, split) {
            Error(split_guard.Unread) -> again()
            Ok(False) -> give_up(split_parts.over_code)
            Ok(True) ->
              case split_rights.still_within(context, split.lead_agent, agent) {
                Ok(True) -> next(False)
                Ok(False) -> give_up("agent_not_available")
                Error(written_agent.NotThere) | Error(written_agent.Unknown) ->
                  again()
              }
          }
        }
      }
  }
}

/// Another agent must not continue the journal of a turn.
fn with_its_reports(
  context: Context,
  turn_id: String,
  claim_number: Int,
  next: fn() -> Response,
) -> Response {
  case opening.has_reports_of_now(context, turn_id, claim_number) {
    Ok(True) -> next()
    Ok(False) -> give_up(context, turn_id, claim_number, "reports_changed")
    Error(_) -> reply.problem("try_again", 503)
  }
}

/// The person may not have this turn any more, so no engine gets it. The engine
/// hears that there is nothing to do and asks for the next one.
fn give_up(
  context: Context,
  turn_id: String,
  claim_number: Int,
  code: String,
) -> Response {
  case sessions.fail_turn(context.turns, turn_id:, claim_number:, code:) {
    Ok(_) -> wisp.response(204)
    Error(refusal) -> reply.refuse(refusal)
  }
}

/// Whose files the turn finds in its sandbox. The engine tells the model: `kept`
/// is the disk of the person, `one_turn` the empty one of a team agent, and with
/// `main_busy` another conversation works on the disk of the person.
fn home_of(
  team: Option(String),
  turn_id: String,
  sandbox_name: String,
) -> String {
  case sandbox_name == sessions.sandbox_operations.turn_name(turn_id), team {
    False, _ -> "kept"
    True, Some(_) -> "one_turn"
    True, None -> "main_busy"
  }
}

/// An empty `sandbox_name` grants no sandbox.
fn grant(
  context: Context,
  turn_id: String,
  session_id: String,
  claim_number: Int,
  question: String,
  sandbox_name: String,
  team: Option(String),
  written: Option(Answering),
  splits: Bool,
  personal_tools: List(String),
  instructions: String,
) -> Response {
  let #(agent, tools) = case context.reports {
    [] -> #("personal", [])
    [_, ..] -> #("compare_reports", [mcp_hub.read_tool])
  }
  let tools =
    agent_powers.granted(
      option.map(written, fn(written) { written.agent }),
      list.append(offered(context, tools, splits), personal_tools),
      for_servers: tools_api.is_ours,
    )
  let grant =
    identity.Grant(
      turn_id:,
      session_id:,
      claim_number:,
      agent:,
      model: context.model,
      tools:,
      written_agent: option.map(written, fn(written) { written.version }),
    )
  let sandbox_name = case agent_powers.has_sandbox(grant) {
    True -> sandbox_name
    False -> ""
  }
  let sandbox = case access.sandbox(context), sandbox_name {
    None, _ | Some(_), "" -> json.null()
    Some(launcher), name ->
      json.object([
        #("url", json.string(launcher.url)),
        #("name", json.string(name)),
        #("key", json.string(launcher.key(name))),
        #("home", json.string(home_of(team, turn_id, name))),
      ])
  }
  use check <- goal_check.of_claim(context, session_id, turn_id)
  use script <- trigger_script.of_claim(context, session_id, turn_id)
  case
    identity.issue_turn_token(
      context.turn_key,
      context.clock,
      grant:,
      lifetime_seconds: context.turn_seconds,
    )
  {
    Error(refusal) -> reply.defect("turn token: " <> string.inspect(refusal))
    Ok(token) ->
      reply.ok(
        list.append(
          [
            #("turn_id", json.string(turn_id)),
            #("question", json.string(question)),
            #("model", json.string(context.model)),
            #(
              "model_profile",
              json.string(model_profile.name(context.model_profile)),
            ),
            #("sees_images", json.bool(models.image_tokens(context.route) > 0)),
            #("tools", json.array(tools, json.string)),
            #("reports", json.array(context.reports, json.string)),
            #("sandbox", sandbox),
            #("agent", json.nullable(written, written_json)),
            #("own_instructions", json.string(instructions)),
            #("token", json.string(token)),
            #("claim_seconds", json.int(context.claim_seconds)),
          ],
          list.append(check, script),
        ),
        200,
      )
  }
}

fn offered(
  context: Context,
  tools: List(String),
  splits: Bool,
) -> List(String) {
  let tools = send.granted(context, tools)
  case splits {
    True -> list.append(tools, [split_task.tool])
    False -> tools
  }
}

/// The engine puts the instructions below its own rules.
fn written_json(written: Answering) -> json.Json {
  json.object([
    #("name", json.string(written.name)),
    #("instructions", json.string(written.agent.instructions)),
    #("skills", json.bool(written.agent.skills != [])),
  ])
}
