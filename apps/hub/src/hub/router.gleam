//// HTTP surface of the hub: which request goes where.

import airflow
import gleam/http
import gleam/http/response
import gleam/option.{None, Some}
import hub/claim_api
import hub/connections_api
import hub/context.{type Context}
import hub/engine_api
import hub/file_turn_api
import hub/history_api
import hub/hook_api
import hub/image_api
import hub/mattermost/webhook
import hub/mcp_endpoint
import hub/public_api
import hub/record
import hub/routes
import hub/sandbox_operations
import hub/scim_api
import hub/send
import hub/sign_in
import hub/skill_turn_api
import hub/tasks_api
import hub/teams_messages_api
import hub/turn_end
import hub/web_ui
import identity
import wisp.{type Request, type Response}

/// Bytes of a request of the user.
const body_limit = 200_000

/// Bytes of a request of the engine: messages with documents, or an answer.
const engine_body_limit = 1_000_000

/// Bytes of a call: long arguments, or a list of calls, as JSON inside of JSON.
const call_body_limit = 4_000_000

/// Bytes of a request of the company directory: a group with all its members.
const directory_body_limit = 4_000_000

/// Bytes of a list of events: the results of several calls at once.
const events_body_limit = 8_000_000

/// Serves everything but the streaming routes, which Mist gets first.
pub fn handle(request: Request, context: Context) -> Response {
  use <- wisp.log_request(request)
  use <- wisp.rescue_crashes
  let request = wisp.set_max_body_size(request, body_limit)
  let path = wisp.path_segments(request)
  case routes.find(path) {
    Some(routes.PublicApi(path:)) -> public_api.handle(request, context, path)
    Some(routes.WebUi(path:)) -> web_ui.handle(request, context.web_ui, path)
    Some(routes.Bookmark(address:)) -> {
      use <- wisp.require_method(request, http.Get)
      case context.web_ui {
        None -> wisp.not_found()
        Some(_) -> wisp.redirect(address)
      }
    }
    Some(routes.CompanySignIn) -> sign_in.handle(request, context)
    Some(routes.ConnectionCallback(server:)) ->
      connections_api.finish(request, context, server)
    Some(routes.Health) -> wisp.ok()
    Some(routes.Scim(path:)) -> {
      let request = wisp.set_max_body_size(request, directory_body_limit)
      scim_api.handle(request, context, path)
    }
    Some(routes.Mcp) -> mcp_endpoint.handle(request, context)
    Some(routes.OpenAi(_)) -> wisp.not_found()
    Some(routes.WhatsAppWebhook) -> webhook.handle(request, context)
    Some(routes.Hook(trigger:)) -> {
      use <- wisp.require_method(request, http.Post)
      let request = wisp.set_max_body_size(request, hook_api.body_limit)
      hook_api.receive(request, context, trigger)
    }
    Some(routes.TeamsActivities) -> {
      use <- wisp.require_method(request, http.Post)
      let limit = teams_messages_api.body_limit
      let request = wisp.set_max_body_size(request, limit)
      teams_messages_api.receive(request, context)
    }
    // Public keys are no secret: a gateway checks turn tokens with them. It
    // asks again every minute, or a new key would stay unknown for longer.
    Some(routes.PublicKeys) -> {
      use <- wisp.require_method(request, http.Get)
      wisp.json_response(identity.public_keys(context.turn_key), 200)
      |> response.set_header("cache-control", "max-age=60")
    }
    Some(routes.SandboxOperation(step:)) ->
      sandbox_operations.handle(request, context, step)
    Some(routes.ClaimTurn) -> {
      use <- record.require_token(
        context,
        request,
        context.engine_token,
        "engine/claim",
      )
      use <- wisp.require_method(request, http.Post)
      claim_api.claim(request, context)
    }
    Some(routes.Turn(id: turn_id, action:)) -> {
      use <- wisp.require_method(request, http.Post)
      let limit = case action {
        "events" -> events_body_limit
        "images" -> image_api.body_limit
        "files" -> file_turn_api.body_limit
        "send" -> call_body_limit
        _ -> engine_body_limit
      }
      let request = wisp.set_max_body_size(request, limit)
      case action {
        "model-calls" -> engine_api.model_call(request, context, turn_id)
        "tool-calls" -> engine_api.tool_call(request, context, turn_id)
        "events" -> history_api.record(request, context, turn_id)
        "images" -> image_api.keep(request, context, turn_id)
        "files" -> file_turn_api.call(request, context, turn_id)
        "tasks" -> tasks_api.call(request, context, turn_id)
        "skills" -> skill_turn_api.call(request, context, turn_id)
        "steering" -> history_api.steering(request, context, turn_id)
        "history" -> history_api.read(request, context, turn_id)
        "context" -> history_api.prepare(request, context, turn_id)
        "list-results" -> history_api.list_results(request, context, turn_id)
        "read-result" -> history_api.read_result(request, context, turn_id)
        "edit-result" -> history_api.edit_result(request, context, turn_id)
        "renew" -> engine_api.renew(request, context, turn_id)
        "release" -> engine_api.release(request, context, turn_id)
        "send" -> send.handle(request, context, turn_id)
        "wait" -> send.wait(request, context, turn_id)
        "finish" -> turn_end.finish(request, context, turn_id)
        "fail" -> turn_end.fail(request, context, turn_id)
        "stopped" -> turn_end.stopped(request, context, turn_id)
        _ -> wisp.not_found()
      }
    }
    // The settings choose this path, and `hub/company` lets none of the above.
    None if path == context.callback_path -> sign_in.handle(request, context)
    // Their paths are settings too.
    None -> airflow.handle(request, context.airflow)
  }
}
