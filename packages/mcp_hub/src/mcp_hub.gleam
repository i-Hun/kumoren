//// Public entry of the mcp_hub module. Other packages import only this file.
////
//// Documents are the files of a report product, never changed; only white-listed fields
//// of a report leave this module. agentgateway asks it about each MCP call (ADR-0006).

import gleam/option.{type Option, None, Some}
import gleam/otp/supervision.{type ChildSpecification}
import gleam/result
import mcp_hub/adapters
import mcp_hub/add_document/handler as add
import mcp_hub/catalog
import mcp_hub/catalog_store/postgres as catalog_postgres
import mcp_hub/decide_call/ext_mcp
import mcp_hub/describe_tool/handler as describe
import mcp_hub/domain
import mcp_hub/find_tools/handler as find
import mcp_hub/gateway_config
import mcp_hub/give_key/handler as give_key
import mcp_hub/keep_key/handler as keep_key
import mcp_hub/key_store/postgres as key_postgres
import mcp_hub/list_routes/handler as list_routes
import mcp_hub/list_scope_servers/handler as list_scope_servers
import mcp_hub/list_tools/handler as list_tools
import mcp_hub/offered
import mcp_hub/person_keys
import mcp_hub/ports
import mcp_hub/provider/http as provider
import mcp_hub/publish_server/handler as publish
import mcp_hub/read_document/handler as read
import mcp_hub/rotation
import mcp_hub/server_key
import mcp_hub/server_sign_in
import mcp_hub/store_keys
import mcp_hub/vault
import mcp_hub/verify_citations/handler as verify
import pog

/// Its functions are for this module; other packages only pass it on.
pub type DocumentStore =
  ports.DocumentStore

/// The digest of the document. `AlreadyThere` means that the same body came
/// before and nothing was written.
pub type Added {
  Added(sha256: String)
  AlreadyThere(sha256: String)
}

/// What a turn may see of a document: `content` holds only the white-listed
/// fields. `sha256` is the digest of the whole body.
pub type Document {
  Document(name: String, sha256: String, content: String)
}

/// A number that an answer quotes, and where it says it is from.
pub type Citation =
  verify.Citation

/// Takes the document, the pointer into it and the value there.
pub const citation = verify.Citation

/// Why a document was not stored or read, or citations were not accepted.
pub type Refusal {
  InvalidName
  InvalidReport
  /// The name already holds another body. A document never changes.
  NameTaken
  /// Not the read tool, or the turn was not granted it.
  ToolDenied
  InvalidTurnId
  /// No such document. Its name is not a document name, or it is not there.
  UnknownDocument
  /// Zero-based index of the first bad citation, without the text of the model.
  InvalidCitation(index: Int)
  TryAgain
  Failed(detail: String)
}

/// The name of the tool that reads a document. A turn has to be granted it.
pub const read_tool = domain.read_tool

/// The documents in the database of the hub.
pub const postgres = adapters.documents

/// Stores a document under a name. The operator's configuration calls it, no model.
pub fn add_document(
  store: DocumentStore,
  name name: String,
  body body: String,
) -> Result(Added, Refusal) {
  case add.handle(store, add.Command(name:, body:)) {
    Ok(domain.Added(sha256:)) -> Ok(Added(sha256))
    Ok(domain.AlreadyThere(sha256:)) -> Ok(AlreadyThere(sha256))
    Error(add.InvalidName) -> Error(InvalidName)
    Error(add.InvalidReport) -> Error(InvalidReport)
    Error(add.NameTaken) -> Error(NameTaken)
    Error(add.TryAgain) -> Error(TryAgain)
    Error(add.Failed(detail:)) -> Error(Failed(detail:))
  }
}

/// Reads one document for a turn, whose id came from a verified token.
pub fn read_document(
  store: DocumentStore,
  turn_id turn_id: String,
  granted_tools granted_tools: List(String),
  tool tool: String,
  document document: String,
) -> Result(Document, Refusal) {
  let command = read.Command(turn_id:, granted_tools:, tool:, document:)
  case read.handle(store, command) {
    Ok(read.Document(name:, sha256:, content:)) ->
      Ok(Document(name:, sha256:, content:))
    Error(read.ToolDenied) -> Error(ToolDenied)
    Error(read.InvalidTurnId) -> Error(InvalidTurnId)
    Error(read.UnknownDocument) -> Error(UnknownDocument)
    Error(read.TryAgain) -> Error(TryAgain)
    Error(read.Failed(detail:)) -> Error(Failed(detail:))
  }
}

/// An empty list is `Ok`. The caller decides whether an answer may have none.
pub fn verify_citations(
  store: DocumentStore,
  turn_id turn_id: String,
  citations citations: List(Citation),
) -> Result(Nil, Refusal) {
  case verify.handle(store, verify.Command(turn_id:, citations:)) {
    Ok(Nil) -> Ok(Nil)
    Error(verify.InvalidTurnId) -> Error(InvalidTurnId)
    Error(verify.InvalidCitation(index:)) -> Error(InvalidCitation(index))
    Error(verify.TryAgain) -> Error(TryAgain)
    Error(verify.Failed(detail:)) -> Error(Failed(detail:))
  }
}

/// Why nobody can say who makes a call.
pub type CallerRefusal {
  /// The token is not one of ours, or too old.
  NotSignedIn
  /// The turn of the token has ended, or another engine holds it.
  TurnOver
  /// Nobody could tell now.
  Undecided
  Broken(detail: String)
}

/// `approved` when nobody has to allow a call or a person did.
pub type Approval =
  ports.Approval

/// The two values of `Approval`.
pub const approved = ports.Approved

pub const not_approved = ports.NotApproved

/// Answers the gateway about each call of a tool; without it the gateway sends
/// nothing.
///
/// - `caller` gives the person behind a token and the scopes whose records may be
///   used now.
/// - `approve` gets the token, the `server/tool`, the `params` and the mode of
///   the tool now, and uses up the yes.
/// - `report` gets details that a client must not see.
/// - `authority` signs certificates of gateways and of nobody else; our own pair
///   follows. All three are PEM files.
pub fn decision_channel(
  store: Catalog,
  keys: Keys,
  bind bind: String,
  port port: Int,
  authority authority: String,
  certificate certificate: String,
  key key: String,
  caller caller: fn(String) -> Result(#(String, List(String)), CallerRefusal),
  approve approve: fn(String, String, String, Mode) ->
    Result(Approval, CallerRefusal),
  report report: fn(String) -> Nil,
) -> ChildSpecification(Nil) {
  let caller = fn(token) { caller(token) |> result.map_error(call_error) }
  let approve = fn(token, tool, params, mode) {
    approve(token, tool, params, mode) |> result.map_error(call_error)
  }
  let calls = ports.Calls(caller:, catalog: store, keys:, approve:)
  ext_mcp.Channel(bind:, port:, authority:, certificate:, key:)
  |> ext_mcp.supervised(calls, report)
}

fn call_error(refusal: CallerRefusal) -> ports.CallError {
  case refusal {
    NotSignedIn -> ports.NotSignedIn
    TurnOver -> ports.TurnOver
    Undecided -> ports.CallUndecided
    Broken(detail:) -> ports.CallDefect(detail:)
  }
}

/// The server that is not allowed: its name or address is not valid, or its
/// name is there twice.
pub type GatewayConfigRefusal =
  gateway_config.Refusal

/// Names the server and never its address, which may hold a password.
pub const gateway_config_refusal_to_string = gateway_config.refusal_to_string

/// A server as the configuration of the gateway needs it.
pub type Route =
  gateway_config.Server

/// The configuration file of agentgateway, or the server that is not allowed.
/// `hub` is the `host:port` of the decision channel, `hub_name` is in its
/// certificate. The three files are the gateway's. `public_keys` check the turn
/// tokens.
pub fn gateway_config(
  port port: Int,
  hub hub: String,
  hub_name hub_name: String,
  authority authority: String,
  certificate certificate: String,
  key key: String,
  public_keys public_keys: String,
  issuer issuer: String,
  audience audience: String,
  servers servers: List(Route),
) -> Result(String, GatewayConfigRefusal) {
  gateway_config.render(gateway_config.Settings(
    port:,
    hub:,
    hub_name:,
    authority:,
    certificate:,
    key:,
    public_keys:,
    issuer:,
    audience:,
    servers:,
  ))
}

/// Whether a person is asked about each call of a tool.
pub type Mode =
  catalog.Mode

/// The two values of `Mode`.
pub const allow = catalog.Allow

pub const ask = catalog.Ask

/// Like `ask`, and a list holds nothing beside this tool.
pub const ask_alone = catalog.AskAlone

/// Whether a person is asked about a call.
pub const asks = catalog.asks

/// The servers and their tools. One outside of the given `scopes` does not exist.
pub type Catalog =
  ports.Catalog

/// `reference`, `description` and `mode` of a tool, only for reading.
pub type FoundTool =
  find.Found

/// A tool as an agent names it, with its description.
pub type ListedTool =
  list_tools.Listed

/// What the model needs for a call, and what the hub needs of the server.
pub type Tool =
  describe.Description

/// The version in use now, or once the server is on. `Unchanged`: the same text.
pub type Published {
  Published(version: Int)
  Unchanged(version: Int)
}

/// Why the catalog or a key was not read or changed. After `CatalogUnavailable`
/// the outcome may be unknown: the same call may be sent again.
pub type CatalogRefusal {
  /// Up to 63 lowercase letters, digits and inner hyphens.
  BadServerName
  BadServer(problem: String)
  ServerNameTaken
  NoSuchTool
  NoSuchServer
  /// Lowercase letters, digits, `-` and `_`, and none that HTTP or MCP needs.
  BadHeader
  /// Visible ASCII, up to 8 KB. The refusal does not show it.
  BadKey
  /// It takes the key of each person and no shared one.
  PersonalKeys
  /// This server takes the key of the person, who has given none.
  NotConnected(server: String)
  CatalogUnavailable
  CatalogBroken(detail: String)
  /// The secret store of the company does not answer.
  SecretStoreUnavailable
}

/// The catalog in the database of the hub. A new version is in use at once or
/// not stored at all.
pub const catalog = catalog_postgres.catalog

/// The same catalog with only these tools: `server/tool`, or `server/*` for all.
pub const only = offered.only

/// Why a catalog that `asking` gave reads no server.
pub const modes_unread = offered.Unread

/// The same catalog where a loaded function says what a call of each tool needs:
/// it gets `server/tool` and the mode in the text.
pub const asking = offered.asking

/// Who of those in the scope of a server may use it.
pub type Audience =
  catalog.Audience

pub const everybody = catalog.Everybody

/// Only these teams, as `team/NAME`, at least one.
pub fn only_teams(teams: List(String)) -> Audience {
  catalog.Teams(teams)
}

/// The teams to which a server is limited, none for everybody.
pub fn teams_of(audience: Audience) -> List(String) {
  case audience {
    catalog.Everybody -> []
    catalog.Teams(teams) -> teams
  }
}

/// A server with its switch, audience, text in use and the header of its shared
/// key. It never holds a key.
pub type ScopeServer =
  list_scope_servers.Server

/// Every server of a scope, by name, also those that are switched off. The
/// caller checks who may see them.
pub fn servers_of(
  store: Catalog,
  keys: Keys,
  scope scope: String,
) -> Result(List(ScopeServer), CatalogRefusal) {
  list_scope_servers.handle(store, keys, scope)
  |> result.map_error(catalog_error)
}

/// Whether a server can have this name.
pub const valid_server_name = catalog.valid_name

/// Whether a header can carry the key of a server.
pub const valid_header = vault.valid_header

/// Puts a server into use, or its next version. `body` is JSON: `description`,
/// `protocol` (`2026-07-28` or `2025-11-25`), `url`, `key` (`"shared"`, or how each
/// person signs in, see `catalog.SignIn`) and `tools`. Each has `name`, `description`,
/// `input_schema`, `mode` (`allow`, `ask` or `ask_alone`), `output_schema`, the fields
/// that the model sees (`{"type": "string"}` shows all) and maybe `opens` and
/// `turn_limit`, see `catalog.Tool`. The caller checks who may publish.
pub fn publish_server(
  store: Catalog,
  scope scope: String,
  name name: String,
  body body: String,
  person person: String,
) -> Result(Published, CatalogRefusal) {
  publish.Command(scope:, name:, body:, audience: None, person:)
  |> published(store, _)
}

/// The same, and in one step says who of the scope may use the server.
pub fn publish_server_for(
  store: Catalog,
  scope scope: String,
  name name: String,
  body body: String,
  audience audience: Audience,
  person person: String,
) -> Result(Published, CatalogRefusal) {
  publish.Command(scope:, name:, body:, audience: Some(audience), person:)
  |> published(store, _)
}

fn published(
  store: Catalog,
  command: publish.Command,
) -> Result(Published, CatalogRefusal) {
  case publish.handle(store, command) {
    Ok(ports.NewVersion(version)) -> Ok(Published(version))
    Ok(ports.SameVersion(version)) -> Ok(Unchanged(version))
    Error(publish.InvalidServerName) -> Error(BadServerName)
    Error(publish.InvalidServer(problem:)) -> Error(BadServer(problem:))
    Error(publish.NameTaken) -> Error(ServerNameTaken)
    Error(publish.Store(error)) -> Error(catalog_error(error))
  }
}

/// Whether people may use a server.
pub type Switch =
  catalog.Switch

/// The two values of `Switch`.
pub const on = catalog.On

pub const off = catalog.Off

/// Off, it is gone for everybody. The caller checks who may do that.
pub fn switch_server(
  store: Catalog,
  scope scope: String,
  name name: String,
  to to: Switch,
  person person: String,
) -> Result(Nil, CatalogRefusal) {
  case store.switch(entry(scope, name), to, person) {
    Ok(ports.Switched) -> Ok(Nil)
    Ok(ports.NoServer) -> Error(NoSuchServer)
    Error(error) -> Error(catalog_error(error))
  }
}

/// The best few tools for these words, without their schemas.
pub fn find_tools(
  store: Catalog,
  keys: Keys,
  scopes scopes: List(String),
  person person: String,
  text text: String,
  report report: fn(String) -> Nil,
) -> Result(List(FoundTool), CatalogRefusal) {
  find.handle(store, keys, find.Command(scopes:, person:, text:), report)
  |> result.map_error(catalog_error)
}

/// Every tool of the servers of these scopes, by name.
pub fn list_tools(
  store: Catalog,
  scopes scopes: List(String),
  report report: fn(String) -> Nil,
) -> Result(List(ListedTool), CatalogRefusal) {
  list_tools.handle(store, list_tools.Command(scopes:), report)
  |> result.map_error(catalog_error)
}

pub fn describe_tool(
  store: Catalog,
  scopes scopes: List(String),
  reference reference: String,
) -> Result(Tool, CatalogRefusal) {
  case describe.handle(store, describe.Command(scopes:, reference:)) {
    Ok(tool) -> Ok(tool)
    Error(offered.NoSuchTool) -> Error(NoSuchTool)
    Error(offered.Broken(detail:)) -> Error(CatalogBroken(detail:))
    Error(offered.Store(error)) -> Error(catalog_error(error))
  }
}

pub fn routes(
  store: Catalog,
  report report: fn(String) -> Nil,
) -> Result(List(#(String, String)), CatalogRefusal) {
  list_routes.handle(store, report) |> result.map_error(catalog_error)
}

pub fn gateway_routes(
  store: Catalog,
  keys: Keys,
  report report: fn(String) -> Nil,
) -> Result(List(Route), CatalogRefusal) {
  list_routes.gateway(store, keys, report) |> result.map_error(catalog_error)
}

fn catalog_error(error: ports.StoreError) -> CatalogRefusal {
  case error {
    ports.StoreUnavailable -> CatalogUnavailable
    ports.StoreDefect(detail:) -> CatalogBroken(detail:)
  }
}

/// The encrypted keys of servers, one for a server.
pub type Keys =
  ports.Keys

/// Opens the keys.
pub type Vault =
  vault.Vault

/// The secret is shorter than 32 bytes.
pub type VaultError =
  vault.VaultError

/// Opens the keys with a secret of 32 bytes or more, which only the hub has.
pub const vault = vault.vault

/// The keys in the database of the hub. The last argument asks a provider for a
/// key. `ask_provider` does it over HTTP.
pub fn keys(
  db: pog.Connection,
  vault: Vault,
  ask: fn(String, List(#(String, String))) ->
    Result(String, ports.ProviderError),
) -> Keys {
  key_postgres.keys(db, vault, ask, provider.web)
}

/// The same keys, with these in the place of the providers outside.
pub fn reaching(
  keys: Keys,
  ask: fn(String, List(#(String, String))) ->
    Result(String, ports.ProviderError),
  web: Web,
) -> Keys {
  ports.Keys(..keys, ask:, web:)
}

pub const ask_provider = provider.ask

/// What a person sees and does about their own keys.
pub const person_keys = person_keys.operations

/// One request on the way to a server or its provider.
pub type Web =
  ports.Web

/// The sign-in of an administrator at a server of which only the address is
/// known.
pub const server_sign_in = server_sign_in.operations

/// Keys that stay in the secret store of the company.
pub const store_keys = store_keys.operations

/// A change of the secret of the vault.
pub const rotation = rotation.operations

/// Keeps the key that a server wants in this header and gives the address of now, the
/// only one it is for. `http`, and the gateway for 2025-11-25, get it in clear text.
pub fn keep_server_key(
  store: Catalog,
  keys: Keys,
  scope scope: String,
  server server: String,
  header header: String,
  value value: String,
  person person: String,
) -> Result(String, CatalogRefusal) {
  let command = keep_key.Command(scope:, server:, header:, value:, person:)
  case keep_key.handle(store, keys, command) {
    Ok(url) -> Ok(url)
    Error(keep_key.InvalidHeader) -> Error(BadHeader)
    Error(keep_key.InvalidValue) -> Error(BadKey)
    Error(keep_key.NoSuchServer) -> Error(NoSuchServer)
    Error(keep_key.PersonalKeys) -> Error(PersonalKeys)
    Error(keep_key.NotSealed) -> Error(CatalogBroken("not encrypted"))
    Error(keep_key.Store(error)) -> Error(catalog_error(error))
  }
}

/// The answer of `forget_server_key`, unless there was no key.
pub const key_forgotten = ports.KeyForgotten

/// The server of this scope gets no key from now on.
pub fn forget_server_key(
  keys: Keys,
  scope scope: String,
  server server: String,
  person person: String,
) -> Result(ports.KeyRemoval, CatalogRefusal) {
  keys.forget(entry(scope, server), person)
  |> result.map_error(catalog_error)
}

/// The key for a server that the gateway greets before it asks us, if it can have it.
pub fn key_for_gateway(
  keys: Keys,
  tool: Tool,
  person person: String,
) -> Result(Option(#(String, String)), CatalogRefusal) {
  let command = give_key.Command(tool.server, server: tool.about, person:)
  case give_key.handle(keys, command) {
    Ok(key) -> Ok(key)
    Error(server_key.NotConnected(server:)) -> Error(NotConnected(server:))
    Error(server_key.Store(error)) -> Error(catalog_error(error))
    Error(server_key.SecretStoreAway(_)) -> Error(SecretStoreUnavailable)
  }
}

/// An entry that only names a server: a change of one does not read who may use
/// it.
fn entry(scope: String, name: String) -> catalog.Entry {
  catalog.Entry(name:, scope:, audience: catalog.Everybody)
}
