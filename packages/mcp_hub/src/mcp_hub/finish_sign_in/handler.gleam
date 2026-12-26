//// Slice: ends the sign-in of a person at the provider of a server, and keeps what
//// the provider gave as the key of this person.

import gleam/bool
import gleam/crypto
import gleam/list
import gleam/option
import gleam/result
import mcp_hub/offered
import mcp_hub/ports
import mcp_hub/server_key
import mcp_hub/sign_in.{type Attempt}
import mcp_hub/vault

pub type Command {
  /// `state` and `code` are what the browser brought back to the address of this
  /// server.
  Command(
    scopes: List(String),
    server: String,
    person: String,
    redirect_uri: String,
    /// The person pressed a button for it, and did not only sign in to the hub.
    chosen: Bool,
    attempt: Attempt,
    state: String,
    code: String,
  )
}

pub type Refusal {
  /// Begun by somebody else, or the server has changed or is gone since, or the
  /// person left it meanwhile and has not chosen it again.
  NotYours
  Provider(ports.ProviderError)
  NotSealed
  Store(ports.StoreError)
}

pub fn handle(
  store: ports.Catalog,
  keys: ports.Keys,
  command: Command,
) -> Result(Nil, Refusal) {
  let Command(scopes:, server: name, person:, redirect_uri:, ..) = command
  let Command(attempt:, state:, code:, ..) = command
  use found <- result.try(
    offered.with_sign_in(store, scopes, name) |> result.map_error(Store),
  )
  use #(entry, server, provider) <- result.try(option.to_result(found, NotYours))
  let expected = sign_in.state(attempt, name, person, server.url, provider)
  use <- bool.guard(
    !crypto.secure_compare(<<state:utf8>>, <<expected:utf8>>),
    Error(NotYours),
  )
  use left <- result.try(keys.left(person) |> result.map_error(Store))
  use <- bool.guard(
    !command.chosen && list.contains(left, name),
    Error(NotYours),
  )
  use secret <- result.try(
    server_key.client_secret(keys, name, provider.token_endpoint)
    |> result.map_error(secret_not_read),
  )
  use #(grant, seconds) <- result.try(
    sign_in.exchange(
      keys.ask,
      attempt,
      provider,
      server.url,
      redirect_uri,
      code,
      secret,
    )
    |> result.map_error(Provider),
  )
  use sealed <- result.try(
    vault.seal(
      keys.vault,
      name,
      vault.Person(person),
      vault.personal_header,
      server.url,
      sign_in.grant_to_text(grant),
    )
    |> result.replace_error(NotSealed),
  )
  keys.keep(sealed, seconds, entry, person) |> result.map_error(Store)
}

fn secret_not_read(refusal: server_key.Refusal) -> Refusal {
  case refusal {
    server_key.Store(error) -> Store(error)
    server_key.NotConnected(_) -> NotYours
    server_key.SecretStoreAway(_) -> Store(ports.StoreUnavailable)
  }
}
