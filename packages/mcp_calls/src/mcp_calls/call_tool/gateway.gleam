//// The way to agentgateway.

import ffi
import gleam/bit_array
import gleam/result
import gleam/string
import mcp_calls/ports.{type Gateway}

/// A reply with any status is a reply: its body says what is wrong. But the
/// gateway passes a server's refusal of the request on, whose body is for
/// nobody to read, such as a page of a firewall.
pub fn http(url: String, timeout_ms: Int) -> Gateway {
  fn(headers, body) {
    case
      ffi.http_post(
        url:,
        headers: [#("connection", "close"), ..headers],
        content_type: "application/json",
        body: bit_array.from_string(body),
        timeout_ms:,
      )
    {
      // An error of the gateway has another status, and says what is wrong.
      Ok(#(status, _, reply)) -> read(status, reply)
      Error(_) -> Error(ports.NoReply)
    }
  }
}

/// What the gateway answered, by its status and body.
pub fn read(
  status: Int,
  reply: BitArray,
) -> Result(String, ports.GatewayError) {
  let text =
    bit_array.to_string(reply) |> result.replace_error(ports.ReplyNotText)
  case status, text {
    // How a no of the hub begins, whatever its status (`mcp_hub`).
    401, Ok(body) | 403, Ok(body) | 429, Ok(body) ->
      case string.contains(body, "kumonren refused: ") {
        True -> Ok(body)
        False -> Error(ports.TurnedAway(status))
      }
    401, Error(_) | 403, Error(_) | 429, Error(_) ->
      Error(ports.TurnedAway(status))
    _, _ -> text
  }
}
