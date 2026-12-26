//// Slice: after a person signed in to the hub, the next server that wants a key of
//// theirs and where the browser goes for it. Nobody presses a button for this.

import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import mcp_hub/catalog.{type Server, type SignIn}
import mcp_hub/offered
import mcp_hub/ports
import mcp_hub/renewal
import mcp_hub/server_key
import mcp_hub/sign_in.{type Attempt}

pub type Command {
  Command(
    /// Those whose servers the person may use.
    scopes: List(String),
    person: String,
    /// The servers that had their turn since the person signed in. One with a key
    /// that holds needs none.
    tried: List(String),
    /// The address of a server is this and its name.
    callback: String,
  )
}

/// The names go into a cookie, and a browser takes only 4 KB. The next sign-in goes
/// on with the others.
const most = 30

pub type Next {
  Next(server: String, attempt: Attempt, address: String, tried: List(String))
}

pub fn handle(
  store: ports.Catalog,
  keys: ports.Keys,
  command: Command,
  report: fn(String) -> Nil,
) -> Result(Option(Next), ports.StoreError) {
  use <- bool.guard(list.length(command.tried) >= most, Ok(None))
  use left <- result.try(keys.left(command.person))
  let which = fn(entry: catalog.Entry) {
    catalog.open_to(entry, command.scopes)
    && !list.contains(left, entry.name)
    && !list.contains(command.tried, entry.name)
  }
  use servers <- result.map(offered.servers(store, which, report))
  list.filter_map(servers, fn(found) {
    let #(entry, server) = found
    case server.key {
      catalog.Personal(sign_in) if sign_in.at_sign_in ->
        Ok(#(entry.name, server, sign_in))
      catalog.Personal(_) | catalog.Shared -> Error(Nil)
    }
  })
  |> first(
    keys,
    command,
    _,
    command.tried,
    fn(name, url, person) { renewal.fresh(keys, name, url, person, 0) },
    report,
  )
}

/// A key that holds needs no browser. `check` renews it, and when the provider
/// takes it no more, as after the end of its last session, there is none.
fn first(
  keys: ports.Keys,
  command: Command,
  waiting: List(#(String, Server, SignIn)),
  tried: List(String),
  check: fn(String, String, String) -> Result(Nil, server_key.Refusal),
  report: fn(String) -> Nil,
) -> Option(Next) {
  case waiting {
    [] -> None
    [#(name, server, provider), ..rest] -> {
      let person = command.person
      let on = fn(tried, check) {
        first(keys, command, rest, tried, check, report)
      }
      let pass = fn() {
        let attempt = sign_in.new()
        let back = command.callback <> name
        let address =
          sign_in.address(attempt, name, person, server.url, provider, back)
        Some(Next(server: name, attempt:, address:, tried: [name, ..tried]))
      }
      case check(name, server.url, person) {
        Ok(Nil) -> on(tried, check)
        Error(server_key.NotConnected(_)) -> pass()
        // Such as a client that is not there any more. A new grant may help.
        Error(server_key.Store(ports.StoreDefect(detail:))) -> {
          report(detail)
          pass()
        }
        // The provider is silent. The person waits for no other one: a key that is
        // there counts as good.
        Error(server_key.Store(ports.StoreUnavailable))
        | Error(server_key.SecretStoreAway(_)) ->
          on([name, ..tried], fn(name, url, person) {
            server_key.grant(keys, name, url, person) |> result.replace(Nil)
          })
      }
    }
  }
}
