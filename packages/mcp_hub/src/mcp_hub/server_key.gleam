//// The key of a server, out of the vault. It goes only to the address that it was
//// given for, and that of a person only with the calls of this person.

import gleam/option.{type Option, None, Some}
import gleam/result
import mcp_hub/catalog.{type Server}
import mcp_hub/ports
import mcp_hub/secret_store
import mcp_hub/sign_in.{type Grant}
import mcp_hub/vault.{type Sealed}

pub type Refusal {
  /// The server wants the key of the person, and there is none for the address
  /// that it has now.
  NotConnected(server: String)
  /// Also a key that may not go to the server as it is now.
  Store(ports.StoreError)
  /// The key stays in the secret store of the company, which does not answer.
  SecretStoreAway(server: String)
}

/// The header and the value, or nothing when a server without personal keys has
/// none.
pub fn read(
  keys: ports.Keys,
  name: String,
  server: Server,
  person: String,
) -> Result(Option(#(String, String)), Refusal) {
  case server.key {
    catalog.Personal(_) -> {
      use #(sealed, grant) <- result.map(grant(keys, name, server.url, person))
      Some(#(sealed.header, "Bearer " <> grant.access))
    }
    catalog.Shared -> {
      use sealed <- result.try(
        keys.find(name, vault.Everybody) |> result.map_error(Store),
      )
      case sealed {
        None -> Ok(None)
        Some(sealed) if sealed.url == server.url -> {
          use value <- result.map(open(keys, sealed))
          Some(#(sealed.header, value))
        }
        Some(_) -> Error(defect(name, "is for another address"))
      }
    }
  }
}

/// The secret of our client, when the provider at this address wants one.
pub fn client_secret(
  keys: ports.Keys,
  name: String,
  token_endpoint: String,
) -> Result(Option(String), Refusal) {
  use sealed <- result.try(
    keys.find(name, vault.Everybody) |> result.map_error(Store),
  )
  case sealed {
    Some(sealed)
      if sealed.header == vault.client_secret_header
      && sealed.url == token_endpoint
    -> open(keys, sealed) |> result.map(Some)
    Some(_) | None -> Ok(None)
  }
}

/// What the provider gave for this person.
pub fn grant(
  keys: ports.Keys,
  name: String,
  url: String,
  person: String,
) -> Result(#(Sealed, Grant), Refusal) {
  use sealed <- result.try(
    keys.find(name, vault.Person(person)) |> result.map_error(Store),
  )
  case sealed {
    Some(sealed) if sealed.url == url -> {
      use text <- result.try(open(keys, sealed))
      sign_in.grant_from_text(text)
      |> result.map(fn(grant) { #(sealed, grant) })
      |> result.replace_error(defect(name, "is not a grant"))
    }
    Some(_) | None -> Error(NotConnected(name))
  }
}

/// Only a shared key can stay in the secret store: what a person got at a sign-in
/// is the hub's to keep.
fn open(keys: ports.Keys, sealed: Sealed) -> Result(String, Refusal) {
  use text <- result.try(
    vault.open(keys.vault, sealed)
    |> result.replace_error(defect(sealed.server, "does not open")),
  )
  case sealed.owner {
    vault.Person(_) -> Ok(text)
    vault.Everybody ->
      vault.value(keys.vault, text)
      |> result.map_error(fn(failure) {
        case failure {
          secret_store.Away -> SecretStoreAway(sealed.server)
          secret_store.Unfit(why:) ->
            defect(sealed.server, "cannot be read: " <> why)
        }
      })
  }
}

pub fn defect(name: String, why: String) -> Refusal {
  Store(ports.StoreDefect("the key of server " <> name <> " " <> why))
}
