//// Slice: whether the gateway may send one MCP request to a server. Everything
//// that is not a plain yes is a no. The key of a server comes with the yes.

import gleam/bool
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{type Option, None}
import gleam/result
import mcp_hub/catalog
import mcp_hub/offered
import mcp_hub/ports
import mcp_hub/server_key

/// What the gateway asks. The token is the one that it took from the request.
pub type Command {
  Command(
    servers: List(String),
    method: String,
    params: String,
    token: String,
    /// The place to which the gateway will send, by the name of a server.
    routes: List(#(String, String)),
  )
}

/// Why the gateway may not send the request.
pub type Refusal {
  /// Only a call of a tool can be allowed.
  OtherMethod
  /// Not one server and one tool.
  NotOneTool
  Caller(ports.CallError)
  Offer(offered.Refusal)
  /// The gateway has not read the new place of the server yet.
  Moved(server: String)
  /// No person has said yes to this call, or their yes is used up.
  NeedsYes
  /// The server wants the key of the person, and there is none.
  NotConnected
  /// The secret store that holds the key of this server does not answer.
  SecretStoreAway(server: String)
}

/// A yes with the header that holds the key of the server, if it has one and the
/// gateway did not get it with the request.
pub fn handle(
  calls: ports.Calls,
  command: Command,
) -> Result(Option(#(String, String)), Refusal) {
  use _ <- result.try(case command.method {
    "tools/call" -> Ok(Nil)
    _ -> Error(OtherMethod)
  })
  use name <- result.try(case command.servers {
    [name] -> Ok(name)
    _ -> Error(NotOneTool)
  })
  use tool_name <- result.try(
    json.parse(command.params, decode.at(["name"], decode.string))
    |> result.replace_error(NotOneTool),
  )
  use #(person, scopes) <- result.try(
    calls.caller(command.token) |> result.map_error(Caller),
  )
  use #(server, tool) <- result.try(
    offered.tool(calls.catalog, scopes, name, tool_name)
    |> result.map_error(Offer),
  )
  let place = catalog.place(server.url, server.key)
  use <- bool.guard(
    list.key_find(command.routes, name) != Ok(place),
    Error(Moved(name)),
  )
  use key <- result.try(
    server_key.read(calls.keys, name, server, person)
    |> result.map_error(fn(refusal) {
      case refusal {
        server_key.NotConnected(_) -> NotConnected
        server_key.Store(error) -> Offer(offered.Store(error))
        server_key.SecretStoreAway(server:) -> SecretStoreAway(server)
      }
    }),
  )
  // Last: after a yes that is used up nothing may refuse the call.
  use approval <- result.try(
    calls.approve(
      command.token,
      catalog.reference(name, tool_name),
      command.params,
      tool.mode,
    )
    |> result.map_error(Caller),
  )
  case approval, server.protocol {
    ports.NotApproved, catalog.Stateless
    | ports.NotApproved, catalog.WithSession
    -> Error(NeedsYes)
    ports.Approved, catalog.Stateless -> Ok(key)
    ports.Approved, catalog.WithSession -> Ok(None)
  }
}
