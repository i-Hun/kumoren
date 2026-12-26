//// `ExtMcp`, the gRPC service through which agentgateway asks about every MCP
//// request and result (ADR-0006). The message numbers are those of
//// `ext_mcp.proto` of agentgateway 1.8.1.

import ffi
import gleam/bit_array
import gleam/list
import gleam/option.{None, Some}
import gleam/otp/actor
import gleam/otp/supervision.{type ChildSpecification}
import gleam/result
import gleam/string
import mcp_hub/decide_call/handler
import mcp_hub/offered
import mcp_hub/ports
import protobuf

const service = "/agentgateway.dev.ext_mcp.ExtMcp/"

/// How each no begins, for `mcp_calls`: the client gets it as the answer of a
/// tool that failed.
const refused = "kumonren refused: "

/// Statuses of gRPC. To the gateway each of them is a no.
const invalid_argument = 3

const unimplemented = 12

/// Where the hub listens for the gateway, and the PEM files of both sides:
/// the authority that signs certificates of gateways, and our own pair.
pub type Channel {
  Channel(
    bind: String,
    port: Int,
    authority: String,
    certificate: String,
    key: String,
  )
}

/// Why a message is no question of the gateway.
type QuestionError {
  NotProtobuf
  NotText(field: String)
  NoMetadata(key: String)
}

/// Listens until the process ends. A gateway without a certificate of the
/// authority gets no connection.
pub fn supervised(
  channel: Channel,
  calls: ports.Calls,
  report: fn(String) -> Nil,
) -> ChildSpecification(Nil) {
  use <- supervision.supervisor
  start(channel, calls, report)
}

fn start(
  channel: Channel,
  calls: ports.Calls,
  report: fn(String) -> Nil,
) -> actor.StartResult(Nil) {
  let Channel(bind:, port:, authority:, certificate:, key:) = channel
  {
    use path, message <- ffi.serve_grpc(
      "mcp_decisions",
      bind,
      port,
      authority,
      certificate,
      key,
    )
    answer(calls, report, path, message)
  }
  |> result.map(fn(pid) { actor.Started(pid:, data: Nil) })
  |> result.map_error(fn(failure) {
    actor.InitFailed(ffi.grpc_serve_failure_to_string(failure))
  })
}

/// The answer to one question, or a status that is not OK.
pub fn answer(
  calls: ports.Calls,
  report: fn(String) -> Nil,
  path: String,
  message: BitArray,
) -> Result(BitArray, Int) {
  case path {
    _ if path == service <> "CheckRequest" -> {
      use command <- result.map(
        question(message) |> result.replace_error(invalid_argument),
      )
      case handler.handle(calls, command) {
        Ok(None) -> pass()
        Ok(Some(key)) -> protobuf.message([pass(), added(key)])
        Error(refusal) -> refuse(refusal, report)
      }
    }
    // The gateway asks about a result only after a yes to its call.
    _ if path == service <> "CheckResponse" -> Ok(pass())
    _ -> Error(unimplemented)
  }
}

fn question(message: BitArray) -> Result(handler.Command, QuestionError) {
  use fields <- result.try(read(message))
  use servers <- result.try(
    list.try_map(protobuf.get_all(fields, 1), text(_, "server")),
  )
  use method <- result.try(text(protobuf.get_bytes(fields, 2), "method"))
  let metadata = metadata(protobuf.get_bytes(fields, 3), _)
  use token <- result.try(metadata("token"))
  use routes <- result.try(metadata("routes"))
  let routes =
    string.split(routes, " ") |> list.filter_map(string.split_once(_, "="))
  use params <- result.map(text(protobuf.get_bytes(fields, 4), "params"))
  handler.Command(servers:, method:, params:, token:, routes:)
}

/// A text in a `google.protobuf.Struct`.
fn metadata(message: BitArray, key: String) -> Result(String, QuestionError) {
  use fields <- result.try(read(message))
  list.find_map(protobuf.get_all(fields, 1), fn(entry) {
    use entry <- result.try(read(entry))
    case protobuf.get_bytes(entry, 1) == bit_array.from_string(key) {
      False -> Error(NoMetadata(key))
      True -> {
        use value <- result.try(read(protobuf.get_bytes(entry, 2)))
        text(protobuf.get_bytes(value, 3), key)
      }
    }
  })
  |> result.replace_error(NoMetadata(key))
}

fn read(message: BitArray) -> Result(protobuf.Fields, QuestionError) {
  protobuf.read(message) |> result.replace_error(NotProtobuf)
}

fn text(bytes: BitArray, field: String) -> Result(String, QuestionError) {
  bit_array.to_string(bytes) |> result.replace_error(NotText(field))
}

fn pass() -> BitArray {
  protobuf.bytes(1, <<>>)
}

/// The header takes the place of the same one in the request to the server.
fn added(header: #(String, String)) -> BitArray {
  protobuf.message([protobuf.text(1, header.0), protobuf.text(2, header.1)])
  |> protobuf.bytes(1, _)
  |> protobuf.bytes(4, _)
}

/// The client reads the code: it is all that it learns.
fn refuse(refusal: handler.Refusal, report: fn(String) -> Nil) -> BitArray {
  let broken = fn(detail) {
    report(detail)
    "internal"
  }
  let code = case refusal {
    handler.OtherMethod -> "method_not_allowed"
    handler.NotOneTool -> "invalid_call"
    handler.Caller(ports.NotSignedIn) -> "unauthorized"
    handler.Caller(ports.TurnOver) -> "turn_over"
    handler.Offer(offered.NoSuchTool) -> "unknown_tool"
    handler.NeedsYes -> "needs_yes"
    handler.NotConnected -> "not_connected"
    handler.SecretStoreAway(server:) -> {
      report("the secret store does not give the key of server " <> server)
      "secret_store_unavailable"
    }
    handler.Caller(ports.CallUndecided)
    | handler.Offer(offered.Store(ports.StoreUnavailable)) -> "try_again"
    handler.Moved(server:) -> {
      report("the gateway has another address of server " <> server)
      "try_again"
    }
    handler.Caller(ports.CallDefect(detail:))
    | handler.Offer(offered.Broken(detail:))
    | handler.Offer(offered.Store(ports.StoreDefect(detail:))) -> broken(detail)
  }
  let permission_denied = protobuf.number(1, 1)
  protobuf.bytes(
    3,
    protobuf.message([permission_denied, protobuf.text(2, refused <> code)]),
  )
}
