//// What the operator does so that a restored database is safe to run. A backup
//// is older than the world: it holds rights that were taken away since,
//// signed-in browsers, revoked keys of programs, unused approvals, MCP servers
//// that were switched off since and turns that may have sent something
//// already. The index of the search engine for memory records is not in it.
//// `rights-now` writes down the newest rights of a running installation, and
//// `restored` runs before any hub or engine starts.

import api_keys
import approvals
import audit
import erasure.{type Tombstone}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set
import gleam/string
import hub/erase
import hub/mattermost/inbox
import mattermost
import mcp_hub
import memory
import people
import pog
import registry
import rights
import sessions
import simplifile
import skill_hub
import storage
import trigger_wakes
import triggers
import webhooks

/// Who is written in the records.
const installation = "installation"

const header = "kumonren-rights\t1"

/// The rights as a rights file holds them.
type Newer {
  Newer(
    /// Scope, person and role.
    roles: List(#(String, String, String)),
    /// Scope, skill and the scope that may use it.
    shares: List(#(String, String, String)),
    disabled: List(String),
    erased: List(Tombstone),
  )
}

/// Why the rights were not printed, or a step was not done.
pub type Failure {
  FileNotRead(path: String, reason: simplifile.FileError)
  NotARightsFile(path: String, problem: FileProblem)
  /// `rights` has no public type for what its store says here.
  RolesNotReached(detail: String)
  PersonKeepsRoles(rights.Refusal)
  SharesNotReached(registry.Refusal)
  PeopleNotReached(people.Refusal)
  ApprovalsNotCancelled(approvals.Refusal)
  /// `sessions` has no public type for what its store says here.
  TurnsNotEnded(detail: String)
  OperationsNotFinished(storage.Failure)
  MattermostNotRestored(mattermost.Failure)
  /// `mcp_hub` has no public type for what its store says here.
  ServersNotSwitchedOff(detail: String)
  /// Those of programs.
  KeysNotRevoked(api_keys.Trouble)
  /// What would start on its own.
  TriggersNotPaused(storage.Failure)
  WakesNotEnded(storage.Failure)
  /// Those where programs hear of their turns.
  AddressesStillOn(storage.Failure)
  /// Those of people for MCP servers.
  PersonKeysNotDeleted(storage.Failure)
  /// The one for memory records.
  IndexNotForgotten(memory.Refusal)
  NotCommitted(storage.Failure)
  /// What was erased, and could not be written down or done again.
  ErasuresNotRead(storage.Failure)
  NotErasedAgain(erase.Failure)
}

/// Why a file is no rights file, or not a whole one.
pub type FileProblem {
  OtherHeader
  NoEndLine
  OtherLineCount
  UnknownLine(line: String)
  RoleNamedTwice
}

/// For the terminal.
pub fn failure_to_string(failure: Failure) -> String {
  case failure {
    FileNotRead(path:, reason:) ->
      path <> ": " <> simplifile.describe_error(reason)
    NotARightsFile(path:, problem:) ->
      path
      <> " is not a rights file, nothing was changed: "
      <> problem_to_string(problem)
    RolesNotReached(detail:)
    | TurnsNotEnded(detail:)
    | ServersNotSwitchedOff(detail:) -> detail
    PersonKeepsRoles(refusal) -> string.inspect(refusal)
    SharesNotReached(refusal) -> string.inspect(refusal)
    PeopleNotReached(refusal) -> string.inspect(refusal)
    ApprovalsNotCancelled(refusal) -> string.inspect(refusal)
    MattermostNotRestored(failure) -> string.inspect(failure)
    KeysNotRevoked(trouble) -> string.inspect(trouble)
    IndexNotForgotten(refusal) -> string.inspect(refusal)
    NotErasedAgain(failure) -> erase.failure_to_string(failure)
    AddressesStillOn(failure)
    | ErasuresNotRead(failure)
    | OperationsNotFinished(failure)
    | PersonKeysNotDeleted(failure)
    | TriggersNotPaused(failure)
    | WakesNotEnded(failure)
    | NotCommitted(failure) -> string.inspect(failure)
  }
}

fn problem_to_string(problem: FileProblem) -> String {
  case problem {
    OtherHeader -> "it does not begin with the header"
    NoEndLine -> "it has no end line"
    OtherLineCount -> "its end line does not count the lines before it"
    UnknownLine(line:) ->
      "a line that is not understood: " <> string.inspect(line)
    RoleNamedTwice -> "a role is named twice"
  }
}

/// The current rights as tab separated lines.
pub fn rights_now(db: pog.Connection) -> Result(String, Failure) {
  use roles <- result.try(
    rights.current_roles(db)
    |> result.map_error(fn(error) { RolesNotReached(string.inspect(error)) }),
  )
  use shares <- result.try(
    skill_hub.postgres(db).current_shares()
    |> result.map_error(SharesNotReached),
  )
  use everybody <- result.try(
    people.everybody(people.postgres(db)) |> result.map_error(PeopleNotReached),
  )
  use erased <- result.map(erasure.all(db) |> result.map_error(ErasuresNotRead))
  let lines =
    list.flatten([
      list.map(roles, fn(held) { ["role", held.0, held.1, held.2] }),
      list.map(shares, fn(share) { ["share", share.0, share.1, share.2] }),
      list.filter_map(everybody, fn(listed) {
        case listed.status == people.Disabled {
          True -> Ok(["disabled", listed.person.id])
          False -> Error(Nil)
        }
      }),
      list.map(erased, fn(one) {
        let kind = erasure.kind(one.subject)
        let id = erasure.id(one.subject)
        ["erased", kind, id, int.to_string(one.erased_at)]
      }),
    ])
    |> list.map(string.join(_, "\t"))
  let end = "end\t" <> int.to_string(list.length(lines))
  string.join([header, ..list.append(lines, [end])], "\n")
}

/// Every step may be run again. After an `Error` the steps before it are done,
/// and the command is run once more. A rights file that does not pass changes
/// nothing.
pub fn restored(
  db: pog.Connection,
  rights_file: Option(String),
) -> Result(String, Failure) {
  use newer <- result.try(case rights_file {
    None -> Ok(None)
    Some(path) -> read(path) |> result.map(Some)
  })
  use withdrawn <- result.try(case newer {
    None -> Ok("rights: not compared, what was taken away since stays")
    Some(newer) -> withdraw(db, newer)
  })
  use signed_out <- result.try(
    people.sign_everyone_out(db) |> result.map_error(PeopleNotReached),
  )
  // Nobody knows which of them their owners revoked since the backup.
  use program_keys <- result.try(
    api_keys.revoke_every(db) |> result.map_error(KeysNotRevoked),
  )
  use addresses <- result.try(
    webhooks.turn_off_every(db) |> result.map_error(AddressesStillOn),
  )
  // One removed since the backup would start again.
  use paused <- result.try(
    triggers.pause_every(db) |> result.map_error(TriggersNotPaused),
  )
  use wakes <- result.try(
    trigger_wakes.restore(db) |> result.map_error(WakesNotEnded),
  )
  use cancelled <- result.try(
    approvals.cancel_all(db) |> result.map_error(ApprovalsNotCancelled),
  )
  use ended <- result.try(
    sessions.postgres_turns(db).end_unfinished()
    |> result.map_error(fn(error) { TurnsNotEnded(string.inspect(error)) }),
  )
  use finished <- result.try(
    sessions.sandbox_operations.finish_all(db)
    |> result.map_error(OperationsNotFinished),
  )
  // After the turns ended, so that nothing keeps a conversation busy.
  use erased <- result.try(case newer {
    None -> Ok("erasures: not compared, what was erased since is back")
    Some(newer) ->
      erase.again(db, newer.erased)
      |> result.map(fn(count) {
        "erasures: " <> int.to_string(count) <> " done again"
      })
      |> result.map_error(NotErasedAgain)
  })
  use bot <- result.try(
    mattermost.restored(db, overlap_ms: inbox.overlap_ms)
    |> result.map_error(MattermostNotRestored),
  )
  use servers <- result.try(
    mcp_hub.catalog(db).switch_all_off()
    |> result.map_error(fn(error) {
      ServersNotSwitchedOff(string.inspect(error))
    }),
  )
  use keys <- result.try(
    mcp_hub.person_keys.forget_all(db)
    |> result.map_error(PersonKeysNotDeleted),
  )
  use _ <- result.map(
    memory.forget_index(db) |> result.map_error(IndexNotForgotten),
  )
  [
    withdrawn,
    "sign-in: "
      <> int.to_string(signed_out.sessions)
      <> " browser sessions ended, "
      <> int.to_string(signed_out.people)
      <> " people have to sign in again",
    "api keys: " <> int.to_string(program_keys) <> " revoked",
    "notifications: " <> int.to_string(addresses) <> " addresses switched off",
    "triggers: " <> int.to_string(paused) <> " paused",
    "wakes: " <> int.to_string(wakes) <> " ended",
    "approvals: " <> int.to_string(cancelled) <> " cancelled",
    "turns: " <> int.to_string(ended) <> " ended",
    "sandbox operations: " <> int.to_string(finished) <> " finished",
    erased,
    "mattermost: "
      <> int.to_string(bot.codes)
      <> " link codes deleted, "
      <> int.to_string(bot.links)
      <> " accounts unlinked, "
      <> int.to_string(bot.posts)
      <> " posts closed",
    "mcp servers: "
      <> int.to_string(servers)
      <> " switched off, "
      <> int.to_string(keys)
      <> " keys of people deleted",
    "memory index: to be built again",
  ]
  |> string.join("\n")
}

/// What the file does not have is taken away, in one transaction.
fn withdraw(db: pog.Connection, newer: Newer) -> Result(String, Failure) {
  use tx <- storage.transaction(db, on_failure: NotCommitted)
  use roles <- result.try(
    rights.limit_roles_in(tx, newer.roles, installation)
    |> result.map_error(fn(error) { RolesNotReached(string.inspect(error)) }),
  )
  use shares <- result.try(
    skill_hub.postgres(tx).limit_shares(newer.shares, installation)
    |> result.map_error(SharesNotReached),
  )
  use disabled <- result.map(disable(tx, newer.disabled))
  "rights: "
  <> int.to_string(roles)
  <> " roles withdrawn or lowered, "
  <> int.to_string(shares)
  <> " shares taken back, "
  <> int.to_string(disabled)
  <> " people disabled"
}

/// The number of people who were not disabled before. Unknown people and the
/// local user, who cannot be disabled, are passed over.
fn disable(tx: pog.Connection, ids: List(String)) -> Result(Int, Failure) {
  let store = people.in_transaction(tx)
  use everybody <- result.try(
    people.everybody(store) |> result.map_error(PeopleNotReached),
  )
  let listed = set.from_list(ids)
  let found =
    list.filter(everybody, fn(one) {
      set.contains(listed, one.person.id)
      && one.person.id != people.local_user.id
    })
  use _ <- result.map(
    list.try_each(found, fn(one) {
      let person = one.person.id
      use _ <- result.try(case one.status == people.Disabled {
        True -> Ok(Nil)
        False ->
          people.disable(store, person_id: person, by: audit.Installation)
          |> result.map_error(PeopleNotReached)
      })
      rights.remove_person(
        rights.in_transaction(tx),
        member: person,
        by: installation,
      )
      |> result.map_error(PersonKeepsRoles)
    }),
  )
  list.count(found, fn(one) { one.status != people.Disabled })
}

fn read(path: String) -> Result(Newer, Failure) {
  use text <- result.try(
    simplifile.read(path) |> result.map_error(FileNotRead(path, _)),
  )
  parse(text) |> result.map_error(NotARightsFile(path, _))
}

fn parse(text: String) -> Result(Newer, FileProblem) {
  let lines = case list.reverse(string.split(text, "\n")) {
    ["", ..rest] -> list.reverse(rest)
    all -> list.reverse(all)
  }
  case lines {
    [first, ..rest] if first == header ->
      case list.reverse(rest) {
        [last, ..body] -> {
          use _ <- result.try(ending(last, list.length(body)))
          use newer <- result.try(list.try_fold(
            body,
            Newer([], [], [], []),
            entry,
          ))
          once_each(newer)
        }
        [] -> Error(NoEndLine)
      }
    _ -> Error(OtherHeader)
  }
}

fn ending(line: String, count: Int) -> Result(Nil, FileProblem) {
  case line == "end\t" <> int.to_string(count) {
    True -> Ok(Nil)
    False -> Error(OtherLineCount)
  }
}

fn entry(newer: Newer, line: String) -> Result(Newer, FileProblem) {
  let fields = string.split(line, "\t")
  case list.contains(fields, ""), fields {
    False, ["role", scope, person, "member" as role]
    | False, ["role", scope, person, "lead" as role]
    -> Ok(Newer(..newer, roles: [#(scope, person, role), ..newer.roles]))
    False, ["share", scope, name, with] ->
      Ok(Newer(..newer, shares: [#(scope, name, with), ..newer.shares]))
    False, ["disabled", person] ->
      Ok(Newer(..newer, disabled: [person, ..newer.disabled]))
    False, ["erased", kind, id, at] ->
      case erasure.subject(kind, id), int.parse(at) {
        Ok(subject), Ok(at) -> {
          let one = erasure.Tombstone(subject, at)
          Ok(Newer(..newer, erased: [one, ..newer.erased]))
        }
        _, _ -> Error(UnknownLine(line))
      }
    _, _ -> Error(UnknownLine(line))
  }
}

/// Two roles of one person in one scope do not say which one holds.
fn once_each(newer: Newer) -> Result(Newer, FileProblem) {
  let held = list.map(newer.roles, fn(role) { #(role.0, role.1) })
  case set.size(set.from_list(held)) == list.length(held) {
    True -> Ok(newer)
    False -> Error(RoleNamedTwice)
  }
}
