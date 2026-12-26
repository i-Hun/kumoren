//// Slice: keeps the shared key of a server for the address that it has now. A
//// server with personal keys has one only for the secret of our client, and that
//// is for the token endpoint of its provider.
//// A key may also stay in the secret store of the company: then we seal where it
//// is, not the key.

import gleam/bool
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import mcp_hub/catalog
import mcp_hub/offered
import mcp_hub/ports
import mcp_hub/secret_store
import mcp_hub/vault

/// `value` is the key itself: do not log this record.
pub type Command {
  Command(
    scope: String,
    server: String,
    header: String,
    value: String,
    person: String,
  )
}

/// None of them holds the value.
pub type Refusal {
  InvalidHeader
  InvalidValue
  /// It is not in this scope, is switched off or has no published text.
  NoSuchServer
  /// Its text says that each person has a key of their own.
  PersonalKeys
  NotSealed
  Store(ports.StoreError)
}

/// Why no place in the secret store was kept.
pub type Unkept {
  /// The store gave no key from it.
  Unread(secret_store.Failure)
  Refused(Refusal)
}

/// Gives the address that the key is for.
pub fn handle(
  servers: ports.Catalog,
  keys: ports.Keys,
  command: Command,
) -> Result(String, Refusal) {
  use <- bool.guard(!valid_header(command), Error(InvalidHeader))
  use <- bool.guard(!vault.valid_value(command.value), Error(InvalidValue))
  keep(servers, keys, command, command.value)
}

/// Like `handle` for a key that stays in the secret store: `value` says where.
/// The key is read once now, so that a wrong place shows at once.
pub fn from_store(
  servers: ports.Catalog,
  keys: ports.Keys,
  command: Command,
) -> Result(String, Unkept) {
  use <- bool.guard(!valid_header(command), Error(Refused(InvalidHeader)))
  use _ <- result.try(
    vault.from_store(keys.vault, command.value) |> result.map_error(Unread),
  )
  keep(servers, keys, command, vault.stored_at(command.value))
  |> result.map_error(Refused)
}

fn valid_header(command: Command) -> Bool {
  vault.valid_header(string.lowercase(command.header))
}

fn keep(
  servers: ports.Catalog,
  keys: ports.Keys,
  command: Command,
  secret: String,
) -> Result(String, Refusal) {
  let header = string.lowercase(command.header)
  use entries <- result.try(servers.entries() |> result.map_error(Store))
  use entry <- result.try(
    list.find(entries, fn(entry) {
      entry.name == command.server && entry.scope == command.scope
    })
    |> result.replace_error(NoSuchServer),
  )
  use text <- result.try(
    offered.server(servers, entry) |> result.map_error(Store),
  )
  use server <- result.try(case text {
    Some(offered.Readable(server)) -> Ok(server)
    Some(offered.Unreadable(_)) | None -> Error(NoSuchServer)
  })
  use url <- result.try(case server.key {
    catalog.Shared -> Ok(server.url)
    catalog.Personal(sign_in) if header == vault.client_secret_header ->
      Ok(sign_in.token_endpoint)
    catalog.Personal(_) -> Error(PersonalKeys)
  })
  use sealed <- result.try(
    vault.seal(keys.vault, command.server, vault.Everybody, header, url, secret)
    |> result.replace_error(NotSealed),
  )
  keys.keep(sealed, None, entry, command.person)
  |> result.replace(sealed.url)
  |> result.map_error(Store)
}
