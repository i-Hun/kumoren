//// What a published version of an MCP server says: where it is and which of its
//// tools we offer. A tool that is not in the text does not exist for anybody.
//// Pure.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/uri
import mcp_calls

/// Who of those in the scope of a server may use it.
pub type Audience {
  Everybody
  /// Only these teams, as `team/NAME`.
  Teams(List(String))
}

/// A server: `name` is unique in the installation.
pub type Entry {
  Entry(name: String, scope: String, audience: Audience)
}

/// Whether whoever has these scopes may use the server.
pub fn open_to(entry: Entry, scopes: List(String)) -> Bool {
  list.contains(scopes, entry.scope)
  && case entry.audience {
    Everybody -> True
    Teams(teams) -> list.any(teams, list.contains(scopes, _))
  }
}

/// Which revision of MCP the server speaks.
pub type Protocol {
  /// 2026-07-28: no session.
  Stateless
  /// 2025-11-25: the gateway opens a session for each call.
  WithSession
}

/// What a call of the tool needs.
pub type Mode {
  Allow
  /// A person is asked about each call, or once about a list.
  Ask
  /// For what cannot be taken back: a list holds nothing beside this tool.
  AskAlone
}

/// Whether a person is asked about a call.
pub fn asks(mode: Mode) -> Bool {
  case mode {
    Allow -> False
    Ask | AskAlone -> True
  }
}

/// Whose key a server gets.
pub type KeyOwner {
  /// One for everybody, when there is one.
  Shared
  /// That of the person who asked, and never another one.
  Personal(SignIn)
}

/// The OAuth client that whoever runs the installation has made at the provider. It
/// has no secret. The names are those of RFC 8414 and RFC 6749.
pub type SignIn {
  SignIn(
    authorization_endpoint: String,
    token_endpoint: String,
    client_id: String,
    /// Empty to ask for none.
    scope: String,
    /// The hub connects people right after they sign in to it. The text leaves it
    /// out for yes.
    at_sign_in: Bool,
  )
}

/// Whether people may use a server.
pub type Switch {
  On
  Off
}

/// What of an answer the model may see.
pub type Output =
  mcp_calls.OutputSchema

/// One tool as the published text describes it.
pub type Tool {
  Tool(
    name: String,
    description: String,
    /// JSON.
    input_schema: String,
    /// What of an answer the model may see.
    output: Output,
    mode: Mode,
    /// The argument that is an address, or a list of one, which the tool opens. Without a person's yes
    /// it is only one that they wrote or that this server showed (`mcp_calls`).
    opens: Option(String),
    /// How many calls one turn may make without a person's yes.
    turn_limit: Option(Int),
  )
}

/// A text that `read` accepted.
pub type Server {
  Server(
    url: String,
    protocol: Protocol,
    key: KeyOwner,
    description: String,
    tools: List(Tool),
  )
}

/// Where the calls of a server go and whose key goes with them. A gateway that
/// still knows another place gets no key and no yes.
pub fn place(url: String, key: KeyOwner) -> String {
  case key {
    Shared -> url
    Personal(_) -> "personal:" <> url
  }
}

/// Stricter than the gateway: it takes dots too. It ends the name with an
/// underscore before the name of a tool.
const name_limit = 63

const name_characters = "abcdefghijklmnopqrstuvwxyz0123456789-"

const host_limit = 253

const host_characters = "abcdefghijklmnopqrstuvwxyz0123456789-."

const path_limit = 1024

const path_characters =
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/"

/// Up to 63 lower-case letters, digits and inner hyphens.
pub fn valid_name(name: String) -> Bool {
  made_of(name, name_characters, name_limit)
  && !string.starts_with(name, "-")
  && !string.ends_with(name, "-")
}

/// Up to `limit` of these characters, and one at least.
pub fn made_of(text: String, characters: String, limit: Int) -> Bool {
  text != ""
  && string.length(text) <= limit
  && list.all(string.to_graphemes(text), string.contains(characters, _))
}

/// The parts of a `url`. The path has a slash at least.
pub type Address {
  Address(transport: Transport, host: String, port: Int, path: String)
}

/// Whether the address of a server uses TLS.
pub type Transport {
  Plain
  Encrypted
}

/// Whether `address` can read it.
pub fn valid_url(url: String) -> Bool {
  address(url).host != ""
}

/// Only an address that the gateway reads as it stands, or an empty host. The
/// gateway fills in `$NAME` from its environment, drops a query and takes
/// another port for a wrong one, and one bad address can stop the calls to all
/// servers. It reads `unix` as a socket. To a number in place of a name it sends
/// the `Host` header that the client chose. A password has its own place.
pub fn address(url: String) -> Address {
  let nowhere = Address(transport: Plain, host: "", port: 0, path: "/")
  case uri.parse(url) {
    Ok(uri.Uri(
      scheme: Some(scheme),
      userinfo: None,
      host: Some(host),
      port:,
      path:,
      query: None,
      fragment: None,
    )) -> {
      let path = case path {
        "" -> "/"
        _ -> path
      }
      let transport = case scheme {
        "https" -> Encrypted
        _ -> Plain
      }
      let port =
        option.unwrap(port, case transport {
          Encrypted -> 443
          Plain -> 80
        })
      let valid =
        { transport == Encrypted || scheme == "http" }
        && made_of(host, host_characters, host_limit)
        && host != "unix"
        && !made_of(host, "0123456789.", host_limit)
        && made_of(path, path_characters, path_limit)
        && port > 0
        && port <= 65_535
      case valid {
        True -> Address(transport:, host:, port:, path:)
        False -> nowhere
      }
    }
    _ -> nowhere
  }
}

/// The date that names this revision of MCP.
pub fn protocol_text(protocol: Protocol) -> String {
  case protocol {
    Stateless -> "2026-07-28"
    WithSession -> "2025-11-25"
  }
}

/// How the model names a tool: `server/tool`.
pub fn reference(server: String, tool: String) -> String {
  server <> "/" <> tool
}

/// No slash between a server and a tool.
pub type NotAReference {
  NotAReference(text: String)
}

/// The server and the tool. Whether they exist is not checked.
pub fn read_reference(
  reference: String,
) -> Result(#(String, String), NotAReference) {
  string.split_once(reference, "/")
  |> result.replace_error(NotAReference(reference))
}
