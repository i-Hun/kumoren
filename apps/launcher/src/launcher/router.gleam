//// HTTP surface of the launcher. Everything but a command may be repeated.

import gleam/bit_array
import gleam/crypto
import gleam/dynamic/decode
import gleam/http.{Delete, Get, Post, Put}
import gleam/http/request
import gleam/json.{type Json}
import gleam/result
import identity
import launcher/operation.{type Access, type Action, type Allowance}
import sandbox.{type Output, type Refusal, type State}
import wisp.{type Request, type Response}

/// The operations of the driver by the name of a sandbox. `token` is that of
/// the hub.
pub type Context {
  Context(
    start: fn(String, Allowance) -> Result(Nil, Refusal),
    stop: fn(String) -> Result(Nil, Refusal),
    remove: fn(String) -> Result(Nil, Refusal),
    state: fn(String) -> Result(State, Refusal),
    run: fn(String, String, Int, Allowance) -> Result(Output, Refusal),
    look: fn(String, String, Int) -> Result(Output, Refusal),
    /// Whether whoever runs the sandboxes answers, for the probes.
    ready: fn() -> Result(Nil, Refusal),
    token: String,
    hub_url: String,
  )
}

const body_limit = 1_000_000

/// Every route but `readyz` needs a token. Only the hub may delete a sandbox
/// or look at a background process outside a turn.
pub fn handle(request: Request, context: Context) -> Response {
  use <- wisp.log_request(request)
  use <- wisp.rescue_crashes
  let request = wisp.set_max_body_size(request, body_limit)
  case wisp.path_segments(request) {
    ["readyz"] -> ready(context)
    ["v1", "sandboxes", name, ..rest] -> {
      use access <- require_access(request, context, name)
      let done = fn(_) { wisp.no_content() }
      case request.method, rest {
        Get, [] -> {
          use state <- execute(context, access, operation.State, fn(_) {
            context.state(name)
          })
          answer(200, [#("state", json.string(state_name(state)))])
        }
        Put, [] ->
          execute(
            context,
            access,
            operation.Start,
            fn(allowed) { context.start(name, allowed) },
            done,
          )
        Delete, [] ->
          case context.remove(name) {
            Ok(Nil) -> wisp.no_content()
            Error(refusal) -> refuse(refusal)
          }
        Post, ["stop"] ->
          execute(
            context,
            access,
            operation.Stop,
            fn(_) { context.stop(name) },
            done,
          )
        Post, ["commands"] -> {
          use command, seconds <- with_command(request)
          let run = fn(allowed) { context.run(name, command, seconds, allowed) }
          execute(context, access, operation.Command, run, output)
        }
        Post, ["looks"] ->
          case access {
            operation.Turn(..) -> problem("unauthorized", 401)
            operation.Administrator -> {
              use command, seconds <- with_command(request)
              case context.look(name, command, seconds) {
                Ok(value) -> output(value)
                Error(refusal) -> refuse(refusal)
              }
            }
          }
        _, [] -> wisp.method_not_allowed([Get, Put, Delete])
        _, _ -> wisp.not_found()
      }
    }
    _ -> wisp.not_found()
  }
}

/// Administration is independent of turn admission. A turn needs both the
/// sandbox key and its own grant, and can never delete the agent's disk.
fn require_access(
  request: Request,
  context: Context,
  name: String,
  next: fn(Access) -> Response,
) -> Response {
  case carries(request, context.token) {
    True -> next(operation.Administrator)
    False -> {
      let key = identity.sandbox_key(secret: context.token, name:)
      let id = request.get_header(request, "x-kumonren-turn-id")
      let proof = request.get_header(request, "x-kumonren-turn-token")
      case request.method != Delete && carries(request, key), id, proof {
        True, Ok(id), Ok(proof) if id != "" && proof != "" ->
          next(operation.Turn(context.hub_url, context.token, name, id, proof))
        _, _, _ -> problem("unauthorized", 401)
      }
    }
  }
}

fn carries(request: Request, token: String) -> Bool {
  let given = request.get_header(request, "authorization") |> result.unwrap("")
  crypto.secure_compare(
    bit_array.from_string(given),
    bit_array.from_string("Bearer " <> token),
  )
}

fn ready(context: Context) -> Response {
  case context.ready() {
    Ok(_) -> wisp.ok()
    Error(refusal) -> refuse(refusal)
  }
}

fn execute(
  context: Context,
  access: Access,
  action: Action,
  driver: fn(Allowance) -> Result(a, Refusal),
  success: fn(a) -> Response,
) -> Response {
  case operation.run(access, action, context.state, driver) {
    Ok(value) -> success(value)
    Error(operation.Denied) -> problem("unauthorized", 401)
    Error(operation.Unavailable) -> problem("outcome_unknown", 503)
    Error(operation.Driver(refusal)) -> refuse(refusal)
  }
}

fn state_name(state: State) -> String {
  case state {
    sandbox.Absent -> "absent"
    sandbox.Running -> "running"
    sandbox.Changing -> "changing"
    sandbox.Stopped -> "stopped"
    sandbox.Broken -> "broken"
  }
}

fn with_command(
  request: Request,
  next: fn(String, Int) -> Response,
) -> Response {
  use body <- wisp.require_json(request)
  let decoder = {
    use command <- decode.field("command", decode.string)
    use seconds <- decode.field("timeout_seconds", decode.int)
    decode.success(#(command, seconds))
  }
  case decode.run(body, decoder) {
    Error(_) -> problem("invalid_body", 422)
    Ok(#(command, seconds)) -> next(command, seconds)
  }
}

fn output(value: Output) -> Response {
  answer(200, [
    #("exit_code", json.int(value.exit_code)),
    #("timed_out", json.bool(value.ending == sandbox.TimedOut)),
    #("cut", json.bool(value.extent == sandbox.Cut)),
    #("output", json.string(value.text)),
  ])
}

fn refuse(refusal: Refusal) -> Response {
  case refusal {
    sandbox.InvalidName -> problem("invalid_name", 422)
    sandbox.InvalidCommand -> problem("invalid_command", 422)
    sandbox.NotRunning -> problem("not_running", 409)
    sandbox.NotReady -> problem("not_ready", 503)
    sandbox.UnknownImage -> problem("unknown_image", 422)
    sandbox.UnknownSize -> problem("unknown_size", 422)
    sandbox.OtherImage -> problem("other_image", 422)
    sandbox.OtherSize -> problem("other_size", 422)
    sandbox.Unavailable(detail:) -> {
      wisp.log_warning(detail)
      problem("outcome_unknown", 503)
    }
    sandbox.Failed(detail:) -> {
      wisp.log_error(detail)
      problem("internal", 500)
    }
  }
}

fn problem(code: String, status: Int) -> Response {
  answer(status, [#("error", json.string(code))])
}

fn answer(status: Int, fields: List(#(String, Json))) -> Response {
  json.object(fields) |> json.to_string |> wisp.json_response(status)
}
