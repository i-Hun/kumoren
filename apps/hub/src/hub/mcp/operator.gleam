//// What whoever runs the installation does with MCP servers from the command
//// line: `server read` and `server list` change nothing. `server reseal` changes
//// only the secret that keys are sealed with. For `server publish`,
//// `server on`, `server off`, `server key`, `server key-from-store` and
//// `server forget-key` a person is named, who needs the right to publish in the scope, and the action log keeps
//// their id.

import airflow
import audit
import gleam/bool
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/gateway
import hub/mcp/settings
import hub/record
import mcp_calls
import mcp_hub
import people
import pog
import rights
import simplifile
import storage

/// `person` is the id of whoever answers for the change.
pub type Command {
  ListServers
  /// Seals every stored key with the secret of now.
  ResealKeys
  /// Prints the text for `publish` with all tools that a server has, for a person
  /// to read and to cut. `key` is a header and the file with its value.
  ReadServer(url: String, key: Option(#(String, String)))
  Change(person: String, scope: String, server: String, change: Change)
}

/// The text of a server and its key come from a file, `/dev/stdin` too: an
/// argument would be in the list of processes.
pub type Change {
  PublishServer(file: String)
  SwitchServer(to: mcp_hub.Switch)
  KeepKey(header: String, file: String)
  /// The key stays in the secret store, at this place.
  KeepKeyFromStore(header: String, place: String)
  ForgetKey
}

/// The arguments are no command. Show `usage`.
pub type ParseError {
  UnknownCommand(arguments: List(String))
}

/// Why nothing has changed.
pub type Failure {
  PersonNotRead(people.Refusal)
  PersonNotActive
  RightNotRead(rights.Refusal)
  NotAllowed(person: String, scope: String)
  /// Not allowed, and the refusal is not in the action log.
  RefusalNotRecorded(person: String, scope: String, failure: storage.Failure)
  NoSecret(settings.SecretError)
  /// Why resealing stopped.
  NotResealed(reason: String)
  /// The text of a server has characters that nobody sees.
  TextHides
  ServerNotRead(mcp_calls.ServerNotRead)
  FileNotRead(path: String, reason: simplifile.FileError)
  Refused(mcp_hub.CatalogRefusal)
  /// Why no place in the secret store was kept.
  PlaceNotKept(reason: String)
}

/// All commands in one line.
pub const usage =
  "server list | server reseal | server read URL [HEADER FILE] | server publish PERSON_ID SCOPE NAME FILE | server on|off PERSON_ID SCOPE NAME | server key PERSON_ID SCOPE NAME HEADER FILE | server key-from-store PERSON_ID SCOPE NAME HEADER PATH#FIELD | server forget-key PERSON_ID SCOPE NAME"

const hidden_text =
  "the text holds invisible or direction-changing characters. Take them out, or write them as \\uXXXX"

/// The arguments after `server`.
pub fn parse(arguments: List(String)) -> Result(Command, ParseError) {
  case arguments {
    ["list"] -> Ok(ListServers)
    ["reseal"] -> Ok(ResealKeys)
    ["read", url] -> Ok(ReadServer(url:, key: None))
    ["read", url, header, file] ->
      Ok(ReadServer(url:, key: Some(#(header, file))))
    ["publish", person, scope, server, file] ->
      Ok(Change(person, scope, server, PublishServer(file:)))
    ["on", person, scope, server] ->
      Ok(Change(person, scope, server, SwitchServer(to: mcp_hub.on)))
    ["off", person, scope, server] ->
      Ok(Change(person, scope, server, SwitchServer(to: mcp_hub.off)))
    ["key", person, scope, server, header, file] ->
      Ok(Change(person, scope, server, KeepKey(header:, file:)))
    ["key-from-store", person, scope, server, header, place] ->
      Ok(Change(person, scope, server, KeepKeyFromStore(header:, place:)))
    ["forget-key", person, scope, server] ->
      Ok(Change(person, scope, server, ForgetKey))
    _ -> Error(UnknownCommand(arguments))
  }
}

/// What the servers that the hub itself runs for Airflow know.
pub type Airflows {
  Airflows(
    /// How each person signs in at the server with this address, when it is one
    /// of them.
    sign_in: fn(String) -> Option(Json),
    /// Seals a token that they issued with the secret of now.
    resealed: fn(String) -> String,
  )
}

pub fn airflows(servers: airflow.Servers) -> Airflows {
  Airflows(sign_in: airflow.sign_in(servers, _), resealed: airflow.resealed(
    servers,
    _,
  ))
}

/// The text to print. After an `Error` nothing has changed. `vault` opens the
/// keys of servers.
pub fn run(
  db: pog.Connection,
  vault: fn() -> Result(mcp_hub.Vault, settings.SecretError),
  airflows: Airflows,
  command: Command,
) -> Result(String, Failure) {
  let catalog = mcp_hub.catalog(db)
  case command {
    ListServers -> servers(catalog)
    ResealKeys -> {
      use vault <- result.try(vault() |> result.map_error(NoSecret))
      mcp_hub.rotation.reseal(db, vault, airflows.resealed)
      |> result.map_error(fn(stopped) { NotResealed(stopped.reason) })
    }
    ReadServer(url:, key:) -> {
      use key <- result.try(
        list.try_map(option.values([key]), fn(key) {
          key_value(key.1) |> result.map(fn(value) { #(key.0, value) })
        }),
      )
      mcp_calls.read_server(url:, key:, sign_in: airflows.sign_in(url))
      |> result.map(escape_hidden(_, "\\u"))
      |> result.map_error(ServerNotRead)
    }
    Change(person:, scope:, server:, change:) -> {
      use _ <- result.try(allowed(db, person, scope))
      case change {
        PublishServer(file:) -> {
          use body <- result.try(read(file))
          use <- bool.guard(gateway.hides(body), Error(TextHides))
          mcp_hub.publish_server(catalog, scope:, name: server, body:, person:)
          |> result.map(fn(published) {
            case published {
              mcp_hub.Published(version:) ->
                server <> " has version " <> string.inspect(version) <> "."
              mcp_hub.Unchanged(version:) ->
                server
                <> " has this text already, as version "
                <> string.inspect(version)
                <> "."
            }
          })
          |> result.map_error(Refused)
        }
        SwitchServer(to:) ->
          mcp_hub.switch_server(catalog, scope:, name: server, to:, person:)
          |> result.replace(case to == mcp_hub.on {
            True -> server <> " is on."
            False -> server <> " is off."
          })
          |> result.map_error(Refused)
        KeepKey(header:, file:) -> {
          use keys <- result.try(keys(db, vault))
          use value <- result.try(key_value(file))
          mcp_hub.keep_server_key(
            catalog,
            keys,
            scope:,
            server:,
            header:,
            value:,
            person:,
          )
          |> result.map(fn(url) {
            "The key of " <> server <> " is kept for " <> url
          })
          |> result.map_error(Refused)
        }
        KeepKeyFromStore(header:, place:) -> {
          use keys <- result.try(keys(db, vault))
          mcp_hub.store_keys.keep(
            catalog,
            keys,
            scope,
            server,
            header,
            place,
            person,
          )
          |> result.map(fn(url) {
            "The key of "
            <> server
            <> " stays in the secret store at "
            <> place
            <> " and goes to "
            <> url
          })
          |> result.map_error(fn(not_kept) { PlaceNotKept(not_kept.reason) })
        }
        ForgetKey -> {
          use keys <- result.try(keys(db, vault))
          mcp_hub.forget_server_key(keys, scope:, server:, person:)
          |> result.map(fn(removal) {
            case removal == mcp_hub.key_forgotten {
              True -> server <> " gets no key any more."
              False -> server <> " had no key."
            }
          })
          |> result.map_error(Refused)
        }
      }
    }
  }
}

/// A server may hide words for the model in a description. Here they show, each
/// as `prefix` and its number. After `\u` the JSON means the same, after `\\u`
/// it says the number in place of the character.
pub fn escape_hidden(text: String, prefix: String) -> String {
  string.to_utf_codepoints(text)
  |> list.map(fn(point) {
    let letter = string.from_utf_codepoints([point])
    use <- bool.guard(!gateway.hides(letter), letter)
    let code = string.utf_codepoint_to_int(point)
    case code > 0xFFFF {
      False -> escaped(prefix, code)
      // JSON has two halves for these.
      True ->
        escaped(prefix, 0xD800 + { code - 0x10000 } / 0x400)
        <> escaped(prefix, 0xDC00 + { code - 0x10000 } % 0x400)
    }
  })
  |> string.concat
}

fn escaped(prefix: String, code: Int) -> String {
  prefix <> string.pad_start(int.to_base16(code), to: 4, with: "0")
}

fn servers(catalog: mcp_hub.Catalog) -> Result(String, Failure) {
  let problems = process.new_subject()
  mcp_hub.routes(catalog, report: process.send(problems, _))
  |> result.map(fn(servers) {
    list.map(servers, fn(server) { server.0 <> "  " <> server.1 })
    |> list.append(received(problems))
    |> string.join("\n")
  })
  |> result.map_error(Refused)
}

fn received(problems: Subject(String)) -> List(String) {
  case process.receive(problems, 0) {
    Ok(problem) -> [problem, ..received(problems)]
    Error(Nil) -> []
  }
}

/// A refusal is in the action log, like one of a `team` command.
fn allowed(
  db: pog.Connection,
  person: String,
  scope: String,
) -> Result(Nil, Failure) {
  use active <- result.try(
    people.is_active(people.postgres(db), person_id: person)
    |> result.map_error(PersonNotRead),
  )
  use <- bool.guard(!active, Error(PersonNotActive))
  rights.check(rights.postgres(db), person:, action: rights.Publish, scope:)
  |> result.map_error(fn(refusal) {
    case list.contains([rights.NotFound, rights.Denied], refusal) {
      True -> denied(db, person, scope)
      False -> RightNotRead(refusal)
    }
  })
}

fn denied(db: pog.Connection, person: String, scope: String) -> Failure {
  let entry =
    record.action(
      audit.Person(person),
      None,
      "mcp.server_changed",
      scope,
      audit.Denied,
    )
  case audit.record_action(db, entry) {
    Ok(Nil) -> NotAllowed(person:, scope:)
    Error(failure) -> RefusalNotRecorded(person:, scope:, failure:)
  }
}

fn keys(
  db: pog.Connection,
  vault: fn() -> Result(mcp_hub.Vault, settings.SecretError),
) -> Result(mcp_hub.Keys, Failure) {
  vault()
  |> result.map(mcp_hub.keys(db, _, mcp_hub.ask_provider))
  |> result.map_error(NoSecret)
}

/// Editors and `echo` end a file with a line break.
fn key_value(file: String) -> Result(String, Failure) {
  read(file) |> result.map(string.trim_end)
}

fn read(file: String) -> Result(String, Failure) {
  simplifile.read(file) |> result.map_error(FileNotRead(file, _))
}

/// For the terminal. It never holds a key.
pub fn failure_to_string(failure: Failure) -> String {
  case failure {
    PersonNotRead(refusal) -> string.inspect(refusal)
    PersonNotActive ->
      "this person is unknown, waiting, disabled or has to sign in first"
    RightNotRead(refusal) -> string.inspect(refusal)
    NotAllowed(person:, scope:) -> not_allowed(person, scope)
    RefusalNotRecorded(person:, scope:, failure:) ->
      not_allowed(person, scope)
      <> ", and this was not recorded: "
      <> string.inspect(failure)
    NoSecret(error) -> settings.secret_error_to_string(error)
    NotResealed(reason:) -> "resealing stopped: " <> reason
    TextHides -> hidden_text
    ServerNotRead(problem) -> mcp_calls.server_not_read_to_string(problem)
    FileNotRead(path:, reason:) ->
      path <> ": " <> simplifile.describe_error(reason)
    Refused(refusal) -> refusal_to_string(refusal)
    PlaceNotKept(reason:) -> reason
  }
}

fn not_allowed(person: String, scope: String) -> String {
  person <> " may not publish in " <> scope
}

fn refusal_to_string(refusal: mcp_hub.CatalogRefusal) -> String {
  case refusal {
    mcp_hub.BadServerName ->
      "a name has up to 63 lowercase letters, digits and inner hyphens"
    mcp_hub.BadServer(problem:) -> problem
    mcp_hub.ServerNameTaken -> "a server of another scope has this name"
    mcp_hub.NoSuchServer | mcp_hub.NoSuchTool ->
      "this scope has no such server, or it is off"
    mcp_hub.BadHeader -> "this header cannot carry a key"
    mcp_hub.BadKey -> "a key has visible ASCII characters, up to 8 KB"
    mcp_hub.PersonalKeys ->
      "each person gives this server a key of their own. Only the secret of the client is kept, as client_secret"
    mcp_hub.NotConnected(_) ->
      "each person gives this server a key of their own"
    mcp_hub.CatalogUnavailable -> "the database does not answer"
    mcp_hub.CatalogBroken(detail:) -> detail
    mcp_hub.SecretStoreUnavailable -> "the secret store does not answer"
  }
}
