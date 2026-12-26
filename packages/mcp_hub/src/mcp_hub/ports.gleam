//// What this module needs from the outside. A port is a record of functions;
//// tests pass a fake, the application passes an adapter.

import gleam/option.{type Option}
import mcp_hub/catalog.{type Audience, type Entry, type Mode, type Switch}
import mcp_hub/domain
import mcp_hub/vault.{type Owner, type Sealed, type Vault}

/// Why the store did not do a step.
pub type StoreError {
  /// Not stored, or unknown. Safe to repeat the same request.
  StoreUnavailable
  /// A defect. Repeating will not help.
  StoreDefect(detail: String)
}

/// A document as the store holds it, body included.
pub type Document {
  Document(name: String, sha256: String, body: String)
}

/// The result of a read. The adapter renders the content inside its
/// transaction, so the audit event and the read are one decision.
pub type Read {
  /// No document under this name.
  Unknown
  Read(name: String, sha256: String, content: String)
}

/// `add` gets name, digest and body, `read` the name and the turn, which is
/// then recorded as a reader.
pub type DocumentStore {
  DocumentStore(
    add: fn(String, String, String) -> Result(domain.Stored, StoreError),
    read: fn(String, String) -> Result(Read, StoreError),
    documents_read_by: fn(String) -> Result(List(Document), StoreError),
  )
}

/// Why nobody can say who makes a call.
pub type CallError {
  /// The token is not one of ours, or too old.
  NotSignedIn
  /// The turn of the token has ended, or another engine holds it.
  TurnOver
  /// Nobody could tell now.
  CallUndecided
  CallDefect(detail: String)
}

/// Whether a call may be sent, as far as people have a say in it.
pub type Approval {
  /// Nobody has to allow the call, or a person did.
  Approved
  NotApproved
}

/// What a decision about one call asks.
pub type Calls {
  Calls(
    /// For whom the holder of a token works now, and the scopes whose records may
    /// be used. The agent of a team works for the person who asked it.
    caller: fn(String) -> Result(#(String, List(String)), CallError),
    catalog: Catalog,
    keys: Keys,
    /// Gets the token, the reference of the tool, the `params` and the mode of
    /// the tool now. It uses up the yes of a person. A person who was asked
    /// decides also when the tool asks no more.
    approve: fn(String, String, String, Mode) -> Result(Approval, CallError),
  )
}

/// Why a text did not become the version in use.
pub type PublishError {
  /// The name belongs to a server of another scope.
  ServerNameTaken
  /// The registry holds something that whoever publishes has to settle.
  PublishBlocked(problem: String)
  PublishRefused(StoreError)
}

/// The number of the version in use.
pub type Published {
  NewVersion(Int)
  SameVersion(Int)
}

/// Whether a server could be switched.
pub type Switched {
  /// It is so now, or was before.
  Switched
  /// This scope has no such server.
  NoServer
}

/// The servers of the installation and their published texts.
pub type Catalog {
  Catalog(
    /// Every server that is switched on, by name.
    entries: fn() -> Result(List(Entry), StoreError),
    /// The text in use, or nothing when none was published.
    body: fn(Entry) -> Result(Option(String), StoreError),
    /// Every server of this scope, also those that are switched off.
    all: fn(String) -> Result(List(#(Entry, Switch)), StoreError),
    /// The text and, unless `None`, who may use the server, in one step. Who did
    /// it comes last.
    publish: fn(Entry, String, Option(Audience), String) ->
      Result(Published, PublishError),
    /// Who did it comes last.
    switch: fn(Entry, Switch, String) -> Result(Switched, StoreError),
    /// Whether this tool of a server, named last, is there for whoever asks.
    offers: fn(String, String) -> Bool,
    /// What a call of each tool needs now, read once for a server. It gets
    /// `server/tool` and the mode in the text.
    modes: fn() -> Result(fn(String, Mode) -> Mode, StoreError),
    /// For a restored database: a server may have been switched off since the
    /// backup. How many were on. The installation did it.
    switch_all_off: fn() -> Result(Int, StoreError),
  )
}

/// Whether there was a key to forget.
pub type KeyRemoval {
  KeyForgotten
  NoKey
}

/// Why a provider gave no key.
pub type ProviderError {
  /// The code or the refresh token is not good any more.
  GrantOver
  /// No answer. Nobody knows what became of the request.
  ProviderSilent
  /// Its answer does not fit our settings. Repeating will not help.
  ProviderBroken(detail: String)
}

/// Whether a key of a person has to be renewed.
pub type Age {
  Fresh
  /// Too old, and nobody else asks for the next one now.
  Old
  /// Too old, and somebody else asks.
  Asked
  /// This one is not kept any more.
  Replaced
}

/// The encrypted keys of servers: one for everybody, and one for each person.
pub type Keys {
  Keys(
    /// Opens and closes them.
    vault: Vault,
    /// Sends a form to the token endpoint of a provider, once, and gives the body
    /// of a success.
    ask: fn(String, List(#(String, String))) -> Result(String, ProviderError),
    /// Reaches a server of which only the address is known, and its provider.
    web: Web,
    /// The key of this server and this owner.
    find: fn(String, Owner) -> Result(Option(Sealed), StoreError),
    /// The servers for which this person has a key, with the address it is for.
    connected: fn(String) -> Result(List(#(String, String)), StoreError),
    /// The servers that this person disconnected and has not connected since.
    left: fn(String) -> Result(List(String), StoreError),
    /// Replaces the last one of the same owner. The number is for how many seconds
    /// it holds, if anybody knows. Who did it comes last.
    keep: fn(Sealed, Option(Int), Entry, String) -> Result(Nil, StoreError),
    /// After `Old` everybody else gets `Asked` for half a minute.
    age: fn(Sealed) -> Result(Age, StoreError),
    /// Half a second.
    pause: fn() -> Nil,
    /// Puts the second in the place of the first, which must still be there.
    renew: fn(Sealed, Sealed, Option(Int)) -> Result(Bool, StoreError),
    /// Forgets this key of a person, which the provider does not take any more.
    drop: fn(Sealed) -> Result(Nil, StoreError),
    /// The shared one, of a server of this scope. Who did it comes last.
    forget: fn(Entry, String) -> Result(KeyRemoval, StoreError),
  )
}

/// One request on the way to a server or its provider: a GET, or a POST of this
/// JSON. It follows no redirect. Any status is an answer: the status, the headers
/// with lower-case names, and the body.
pub type Web =
  fn(String, Option(String)) ->
    Result(#(Int, List(#(String, String)), BitArray), ProviderError)
