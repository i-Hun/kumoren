//// How the key of a server is kept: encrypted with a secret that only the hub
//// has, and bound to its server, its owner, its header and the address it is for.

import ffi
import gleam/bit_array
import gleam/bool
import gleam/crypto
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import mcp_hub/secret_store.{type Failure, Unfit}

/// Opens the keys. It never appears in an error or a log.
pub opaque type Vault {
  /// Functions, so that nothing prints a key by accident. `previous` only opens,
  /// while the secret is being changed. `store` reads the secret store of the
  /// company at a place, when there is one.
  Vault(
    key: fn() -> BitArray,
    previous: Option(fn() -> BitArray),
    store: Option(fn(String) -> Result(String, Failure)),
  )
}

pub type Owner {
  Everybody
  Person(id: String)
}

/// What stands in the table.
pub type Sealed {
  Sealed(
    server: String,
    owner: Owner,
    header: String,
    url: String,
    bytes: BitArray,
  )
}

/// Why there is no vault.
pub type VaultError {
  SecretTooShort
}

/// The encryption failed. The key is not in the error.
pub type SealError {
  NotSealed
}

/// Why a sealed key cannot be used.
pub type OpenError {
  /// Another secret, or a row that was changed by hand.
  NotOpened
  NotText
}

const secret_bytes = 32

/// Where the key of a person stands. OAuth asks for this header.
pub const personal_header = "authorization"

/// The shared key of a server with personal keys: the secret of our client, for
/// a provider that wants one. No server gets it. The name is that of RFC 6749.
pub const client_secret_header = "client_secret"

const value_limit = 8192

const header_characters = "abcdefghijklmnopqrstuvwxyz0123456789-_"

/// Headers that say how the request travels, not who sends it. The gateway
/// copies the last three into the body.
const taken_headers = [
  "host", "connection", "keep-alive", "proxy-connection", "transfer-encoding",
  "te", "upgrade", "trailer", "expect", "range", "via", "forwarded", "origin",
  "accept", "accept-encoding", "user-agent", "cookie", "last-event-id",
  "traceparent", "tracestate", "baggage",
]

/// The secret has 32 bytes at least. The same secret opens what it sealed
/// before.
pub fn vault(secret: String) -> Result(Vault, VaultError) {
  use key <- result.map(key_of(secret))
  Vault(key, None, None)
}

/// Opens what the secret before this one has sealed, too.
pub fn accepting(vault: Vault, previous: String) -> Result(Vault, VaultError) {
  use key <- result.map(key_of(previous))
  Vault(..vault, previous: Some(key))
}

/// Reads the keys that stay in the secret store with `store`.
pub fn reading_from(
  vault: Vault,
  store: fn(String) -> Result(String, Failure),
) -> Vault {
  Vault(..vault, store: Some(store))
}

/// Starts what is sealed in place of a shared key that stays in the store. No
/// key starts so: `valid_value` refuses the character.
const in_store = "\u{1}"

/// What to seal for a key that stays at this place.
pub fn stored_at(place: String) -> String {
  in_store <> place
}

/// The shared key that the opened text means: the text itself, or what the
/// secret store holds now at the place that it names.
pub fn value(vault: Vault, text: String) -> Result(String, Failure) {
  case text {
    "\u{1}" <> place -> from_store(vault, place)
    _ -> Ok(text)
  }
}

/// Refuses what no header can carry.
pub fn from_store(vault: Vault, place: String) -> Result(String, Failure) {
  use read <- result.try(case vault.store {
    Some(read) -> Ok(read)
    None -> Error(Unfit("no secret store is set up"))
  })
  use value <- result.try(read(place))
  case valid_value(value) {
    True -> Ok(value)
    False ->
      Error(Unfit(
        "what stands at "
        <> place
        <> " is no key: visible ASCII, up to 8 KB, no space at an end",
      ))
  }
}

fn key_of(secret: String) -> Result(fn() -> BitArray, VaultError) {
  use <- bool.guard(
    bit_array.byte_size(<<secret:utf8>>) < secret_bytes,
    Error(SecretTooShort),
  )
  let key =
    crypto.hmac(<<"kumonren.mcp_hub.vault":utf8>>, crypto.Sha256, <<
      secret:utf8,
    >>)
  Ok(fn() { key })
}

/// Bound to its server, owner, header and address: with another one it does not
/// open.
pub fn seal(
  vault: Vault,
  server: String,
  owner: Owner,
  header: String,
  url: String,
  value: String,
) -> Result(Sealed, SealError) {
  ffi.aes_seal(<<value:utf8>>, vault.key(), about(server, owner, header, url))
  |> result.map(Sealed(server:, owner:, header:, url:, bytes: _))
  |> result.replace_error(NotSealed)
}

/// Fails for another secret, and for a row that was changed by hand: the key of
/// one person does not open as that of another one.
pub fn open(vault: Vault, sealed: Sealed) -> Result(String, OpenError) {
  case open_with(vault.key, sealed) {
    Error(NotOpened) ->
      case vault.previous {
        Some(previous) -> open_with(previous, sealed)
        None -> Error(NotOpened)
      }
    Error(NotText) -> Error(NotText)
    Ok(value) -> Ok(value)
  }
}

/// Whether the secret of now opens it, so that the previous one is not needed.
pub fn is_current(vault: Vault, sealed: Sealed) -> Bool {
  result.is_ok(open_with(vault.key, sealed))
}

fn open_with(
  key: fn() -> BitArray,
  sealed: Sealed,
) -> Result(String, OpenError) {
  let Sealed(server:, owner:, header:, url:, bytes:) = sealed
  ffi.aes_open(bytes, key(), about(server, owner, header, url))
  |> result.replace_error(NotOpened)
  |> result.try(fn(value) {
    bit_array.to_string(value) |> result.replace_error(NotText)
  })
}

/// Only the id of a person, the last part, could have a line break.
fn about(
  server: String,
  owner: Owner,
  header: String,
  url: String,
) -> BitArray {
  let place = server <> "\n" <> header <> "\n" <> url
  case owner {
    Everybody -> <<place:utf8>>
    Person(id:) -> <<place:utf8, "\n":utf8, id:utf8>>
  }
}

/// Lower-case letters, digits, `-` and `_`, and no header that HTTP or MCP
/// needs itself.
pub fn valid_header(header: String) -> Bool {
  header != ""
  && string.length(header) <= 64
  && list.all(string.to_graphemes(header), string.contains(header_characters, _))
  && !list.contains(taken_headers, header)
  && !string.starts_with(header, "mcp-")
  && !string.starts_with(header, "x-kumonren-")
  && !string.starts_with(header, "content-")
}

/// Visible ASCII, and spaces inside: a line break would add a header.
pub fn valid_value(value: String) -> Bool {
  let bytes = <<value:utf8>>
  let size = bit_array.byte_size(bytes)
  size > 0
  && size <= value_limit
  && string.trim(value) == value
  && is_visible(bytes)
}

fn is_visible(bytes: BitArray) -> Bool {
  case bytes {
    <<>> -> True
    <<byte, rest:bits>> if byte >= 32 && byte < 127 -> is_visible(rest)
    _ -> False
  }
}
