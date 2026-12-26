//// What the hub and whoever runs it do with keys that stay in the secret store
//// of the company (ADR-0114).

import gleam/result
import mcp_hub/keep_key/handler as keep_key
import mcp_hub/ports
import mcp_hub/secret_store
import mcp_hub/secret_store/http
import mcp_hub/vault.{type Vault}

/// Why no place was kept, in words for the operator.
pub type NotKept {
  NotKept(reason: String)
}

pub type Operations {
  Operations(
    /// The same vault, which also reads the store at this address, over the HTTP
    /// API of Vault and OpenBao, with the token in this file.
    reading: fn(Vault, String, String) -> Vault,
    /// Keeps that the shared key of a server, or the secret of our client, stays
    /// at a place of the store, as `secret/data/crm#token`, and gives the address
    /// that it goes to. The strings are the scope, the server, the header, the
    /// place and who did it.
    keep: fn(ports.Catalog, ports.Keys, String, String, String, String, String) ->
      Result(String, NotKept),
  )
}

pub const operations = Operations(reading:, keep:)

fn reading(vault: Vault, address: String, token_file: String) -> Vault {
  vault.reading_from(vault, http.reader(address, token_file))
}

fn keep(
  servers: ports.Catalog,
  keys: ports.Keys,
  scope: String,
  server: String,
  header: String,
  place: String,
  person: String,
) -> Result(String, NotKept) {
  let command =
    keep_key.Command(scope:, server:, header:, value: place, person:)
  keep_key.from_store(servers, keys, command)
  |> result.map_error(fn(unkept) { NotKept(words(unkept)) })
}

fn words(unkept: keep_key.Unkept) -> String {
  case unkept {
    keep_key.Unread(secret_store.Away) -> "the secret store does not answer"
    keep_key.Unread(secret_store.Unfit(why:)) -> why
    keep_key.Refused(keep_key.InvalidHeader) -> "this header cannot carry a key"
    keep_key.Refused(keep_key.InvalidValue) -> "this is no place of a key"
    keep_key.Refused(keep_key.NoSuchServer) ->
      "this scope has no such server, or it is off"
    keep_key.Refused(keep_key.PersonalKeys) ->
      "each person gives this server a key of their own. Only the secret of the client is kept, as client_secret"
    keep_key.Refused(keep_key.NotSealed) -> "not encrypted"
    keep_key.Refused(keep_key.Store(ports.StoreUnavailable)) ->
      "the database does not answer"
    keep_key.Refused(keep_key.Store(ports.StoreDefect(detail:))) -> detail
  }
}
