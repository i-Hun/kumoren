//// The settings of the gateway to MCP servers (ADR-0006). `hub/config` reads the
//// environment and calls this with its reader.

import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/uri
import hub/base_url
import hub/company.{type Problem, Invalid, Missing}
import hub/gateway
import mcp_hub

/// What the hub and the gateway have to agree on.
pub type Settings {
  Settings(
    /// A directory with `ca.crt`, `tls.crt` and `tls.key`. The gateway sees its
    /// own pair under the same path. `ca.crt` signs certificates for these two
    /// and for nobody else.
    certificates: String,
    /// Opens the keys of the servers.
    vault: mcp_hub.Vault,
    /// The configuration of the gateway, a file that the hub writes.
    gateway_config: String,
    /// The name of the hub for the gateway, and in the certificate of the hub.
    host: String,
    /// Where the hub reaches the gateway, without a path.
    gateway_url: String,
    /// Where the provider of a server sends the browser of a person back, before the
    /// name of the server. Without `KUMONREN_PUBLIC_URL` nobody can connect an account.
    callback: Option(String),
  )
}

/// After `KUMONREN_PUBLIC_URL`, before the name of a server.
pub const callback_path = "/connections/callback/"

type Get =
  fn(String) -> Option(String)

/// Why the keys of servers cannot be opened. The value is not told.
pub type SecretError {
  /// The setting with this name is not set, or its value is too short.
  NoGoodSecret(name: String)
  SameSecret(name: String)
  /// The setting of the secret store that is wrong or missing.
  BadStore(name: String)
}

/// Where the hub answers the gateway.
pub const decision_port = 4443

/// Where the gateway takes calls.
pub const gateway_port = 3000

pub const secret_name = "KUMONREN_MCP_SECRET"

/// Set only while the secret is being changed: it opens what it has sealed.
pub const previous_name = "KUMONREN_MCP_SECRET_PREVIOUS"

const url_name = "KUMONREN_MCP_GATEWAY_URL"

/// The secret store of the company (ADR-0114): both or neither.
pub const store_address_name = "KUMONREN_VAULT_ADDR"

/// The file with the token of the hub. It is read at each use, so that whoever
/// renews the token only writes the file.
pub const store_token_name = "KUMONREN_VAULT_TOKEN_FILE"

const names = [
  "KUMONREN_MCP_CERTIFICATES",
  secret_name,
  "KUMONREN_MCP_GATEWAY_CONFIG",
  "KUMONREN_MCP_HOST",
  url_name,
]

/// Nothing set means no MCP servers. With a part of the settings the hub does
/// not start. An empty value counts as not set, because Compose passes those.
/// `others` are the secrets that this one may not repeat.
pub fn read(
  get: Get,
  others: List(String),
) -> Result(Option(Settings), Problem) {
  let values = list.map(names, fn(name) { get(name) |> option.unwrap("") })
  use <- bool.guard(list.all(values, string.is_empty), Ok(None))
  use _ <- result.try(
    list.zip(names, values)
    |> list.try_each(fn(setting) {
      case setting {
        #(name, "") -> Error(Missing(name))
        _ -> Ok(Nil)
      }
    }),
  )
  use public_url <- result.try(company.public_url(get))
  let callback = option.map(public_url, fn(url) { url <> callback_path })
  case values {
    [certificates, secret, gateway_config, host, gateway_url] ->
      case
        vault_of(get, secret, others),
        result.map(uri.parse(gateway_url), fn(url) { url.path }),
        gateway.url(Some(gateway_url))
      {
        Error(Repeated), _, _ | Error(TooShort), _, _ ->
          Error(Invalid(secret_name))
        Error(SamePrevious), _, _
        | Error(RepeatedPrevious), _, _
        | Error(PreviousTooShort), _, _
        -> Error(Invalid(previous_name))
        Error(Store(name)), _, _ -> Error(Invalid(name))
        Ok(vault), Ok(""), Ok(_) ->
          Ok(
            Some(Settings(
              certificates:,
              vault:,
              gateway_config:,
              host:,
              gateway_url:,
              callback:,
            )),
          )
        Ok(_), _, _ -> Error(Invalid(url_name))
      }
    _ -> Error(Missing(secret_name))
  }
}

/// For a command that needs the keys and no other setting.
pub fn vault(get: Get) -> Result(mcp_hub.Vault, SecretError) {
  let secret = get(secret_name) |> option.unwrap("")
  vault_of(get, secret, [])
  |> result.map_error(fn(refusal) {
    case refusal {
      Repeated | TooShort -> NoGoodSecret(secret_name)
      PreviousTooShort -> NoGoodSecret(previous_name)
      SamePrevious | RepeatedPrevious -> SameSecret(previous_name)
      Store(name) -> BadStore(name)
    }
  })
}

/// For the terminal or the log.
pub fn secret_error_to_string(error: SecretError) -> String {
  case error {
    NoGoodSecret(name:) -> name <> " is not set or too short"
    SameSecret(name:) -> name <> " is the same as " <> secret_name
    BadStore(name:) -> name <> " is missing or wrong"
  }
}

/// Why a secret opens no vault.
type VaultRefusal {
  /// It is one of the other secrets of the hub.
  Repeated
  TooShort
  PreviousTooShort
  SamePrevious
  /// The previous secret is one of the other secrets of the hub.
  RepeatedPrevious
  /// This setting of the secret store is wrong or missing.
  Store(name: String)
}

/// The `Error` names the setting that is wrong.
fn vault_of(
  get: Get,
  secret: String,
  others: List(String),
) -> Result(mcp_hub.Vault, VaultRefusal) {
  sealing_vault(get, secret, others) |> result.try(with_secret_store(get, _))
}

/// The same vault, which reads the secret store too when it is set up. An `http`
/// address is for a proxy of the store on the same computer only, such as Vault
/// Agent: the token must not cross a network in clear text.
fn with_secret_store(
  get: Get,
  vault: mcp_hub.Vault,
) -> Result(mcp_hub.Vault, VaultRefusal) {
  let address = get(store_address_name) |> option.unwrap("")
  let file = get(store_token_name) |> option.unwrap("")
  case address, file {
    "", "" -> Ok(vault)
    "", _ -> Error(Store(store_address_name))
    _, "" -> Error(Store(store_token_name))
    _, _ ->
      case private(address) {
        True -> Ok(mcp_hub.store_keys.reading(vault, address, file))
        False -> Error(Store(store_address_name))
      }
  }
}

/// `https`, or `http` that does not leave this computer.
fn private(address: String) -> Bool {
  case base_url.check(address, or: Nil), uri.parse(address) {
    Ok(Nil), Ok(url) ->
      case url.scheme, url.host {
        Some("https"), _
        | Some("http"), Some("localhost")
        | Some("http"), Some("127.0.0.1")
        | Some("http"), Some("::1")
        -> True
        _, _ -> False
      }
    _, _ -> False
  }
}

fn sealing_vault(
  get: Get,
  secret: String,
  others: List(String),
) -> Result(mcp_hub.Vault, VaultRefusal) {
  use <- bool.guard(list.contains(others, secret), Error(Repeated))
  use vault <- result.try(
    mcp_hub.vault(secret) |> result.replace_error(TooShort),
  )
  case get(previous_name) |> option.unwrap("") {
    "" -> Ok(vault)
    // The same secret twice changes nothing and hides a mistake.
    previous if previous == secret -> Error(SamePrevious)
    previous -> {
      use <- bool.guard(
        list.contains(others, previous),
        Error(RepeatedPrevious),
      )
      mcp_hub.rotation.accepting(vault, previous)
      |> result.replace_error(PreviousTooShort)
    }
  }
}
