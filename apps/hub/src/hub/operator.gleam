//// What whoever runs the installation does from the command line: to its people
//// (`people`, `administrator ID`, `disable ID`, `enable ID`, `team ...`) and,
//// through `hub/spending`, to their limits and spend; `audit [AFTER_ID]`
//// prints the action log. `erase ID` deletes the content of a person
//// (ADR-0103). `sandboxes` names the disks that a backup copies and
//// `objects` its objects;
//// `rights-now` and `restored` are those of `hub/restore`. The database password is
//// the only right that is asked for.

import audit
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/action_log
import hub/erase
import hub/first_administrator
import hub/kept_objects
import hub/maintenance
import hub/mattermost/inbox
import hub/people_list
import hub/platform_import/hermes
import hub/platform_import/run as platform_import
import hub/restore
import hub/retention_setting
import hub/shut_out
import hub/spend_limits
import hub/spending
import hub/team_board/shared
import jobs
import people
import pog
import rights
import sessions
import storage

/// What the arguments ask for. Ids and names are not checked yet.
pub type Command {
  ListPeople
  NameAdministrator(person_id: String)
  Disable(person_id: String)
  Enable(person_id: String)
  /// The content of this person goes for good.
  Erase(person_id: String)
  Spend(detail: SpendDetail)
  Limits
  /// `None` removes the limit.
  LimitPerson(id: String, micro: Option(Int), every: spend_limits.Every)
  LimitTeam(name: String, limit_micro: Option(Int), every: spend_limits.Every)
  Settle(
    request_id: String,
    model: String,
    input_tokens: Int,
    output_tokens: Int,
    cost_micro: Int,
  )
  AddToTeam(admin_id: String, name: String, person_id: String)
  /// The action log after this id.
  ListActions(after: Int)
  /// The sandboxes with a personal disk, one in a line.
  Sandboxes
  /// The objects that a copy of the bucket needs, one in a line.
  Objects
  /// The last run of every scheduled task.
  Maintenance
  /// The newest rights, to keep beside the backups.
  RightsNow
  /// Makes a restored database safe to run. `None`: without a rights file.
  Restored(rights_file: Option(String))
  /// Takes over another platform from a file, `hub/platform_import/run`.
  Import(file: String)
  /// Takes over what an export of Hermes holds for one person,
  /// `hub/platform_import/hermes`.
  ImportHermes(person_id: String, file: String)
}

/// What `spend` prints: the totals, or a line for each turn.
pub type SpendDetail {
  Totals
  EachTurn
}

/// Why the arguments are no command.
pub type ParseError {
  UnknownCommand(arguments: List(String))
  NotANumber(text: String)
}

/// Why nothing has changed.
pub type Failure {
  NotStored(storage.Failure)
  PersonRefused(people.Refusal)
  NotShutOut(shut_out.Failure)
  /// Some of it may be erased already.
  NotErased(erase.Failure)
  /// The person is unknown, waiting, disabled or has to sign in first.
  PersonNotActive
  RightsRefused(rights.Refusal)
  AdministratorNotNamed(first_administrator.Refusal)
  /// Whoever is named as the administrator may not do this.
  NotAllowed
  /// Not allowed, and the refusal is not in the action log.
  RefusalNotRecorded(storage.Failure)
  SpendingFailed(spending.Failure)
  LogNotRead(storage.Failure)
  SandboxesNotListed(storage.Failure)
  ObjectsNotListed(kept_objects.Failure)
  /// The last runs of the scheduled tasks.
  RunsNotRead(jobs.Failure)
  RestoreFailed(restore.Failure)
  ImportFailed(platform_import.Failure)
}

/// The arguments after the name of the program. Nothing is read or written.
pub fn parse(arguments: List(String)) -> Result(Command, ParseError) {
  case arguments {
    ["people"] -> Ok(ListPeople)
    ["administrator", person_id] -> Ok(NameAdministrator(person_id:))
    ["disable", person_id] -> Ok(Disable(person_id:))
    ["enable", person_id] -> Ok(Enable(person_id:))
    ["erase", person_id] -> Ok(Erase(person_id:))
    ["spend"] -> Ok(Spend(detail: Totals))
    ["spend", "turns"] -> Ok(Spend(detail: EachTurn))
    ["limits"] -> Ok(Limits)
    ["limit", "person", person_id, micro, ..] -> {
      use every <- result.try(every(arguments))
      amount(micro) |> result.map(LimitPerson(person_id, _, every))
    }
    ["limit", "team", name, micro, ..] -> {
      use every <- result.try(every(arguments))
      amount(micro) |> result.map(LimitTeam(name, _, every))
    }
    ["settle", request_id, model, input, output, cost] -> {
      use input <- result.try(number(input))
      use output <- result.try(number(output))
      use cost <- result.map(number(cost))
      Settle(request_id, model, input, output, cost)
    }
    ["team", admin_id, name, person_id] ->
      Ok(AddToTeam(admin_id:, name:, person_id:))
    ["audit"] -> Ok(ListActions(0))
    ["audit", after] -> number(after) |> result.map(ListActions)
    ["sandboxes"] -> Ok(Sandboxes)
    ["objects"] -> Ok(Objects)
    ["maintenance"] -> Ok(Maintenance)
    ["rights-now"] -> Ok(RightsNow)
    ["import", file] -> Ok(Import(file))
    ["import-hermes", person_id, file] -> Ok(ImportHermes(person_id:, file:))
    ["restored", "--without-rights"] -> Ok(Restored(None))
    // A mistyped option is not the name of a file.
    ["restored", "-" <> _] -> Error(UnknownCommand(arguments))
    ["restored", file] -> Ok(Restored(Some(file)))
    _ -> Error(UnknownCommand(arguments))
  }
}

fn amount(text: String) -> Result(Option(Int), ParseError) {
  case text {
    "none" -> Ok(None)
    _ -> number(text) |> result.map(Some)
  }
}

fn every(arguments: List(String)) -> Result(spend_limits.Every, ParseError) {
  spending.every(list.drop(arguments, 4))
  |> option.to_result(UnknownCommand(arguments))
}

fn number(text: String) -> Result(Int, ParseError) {
  int.parse(text) |> result.replace_error(NotANumber(text))
}

/// The text to print. After an `Error` nothing has changed, except that `erase`
/// may have done a part.
pub fn run(db: pog.Connection, command: Command) -> Result(String, Failure) {
  case command {
    ListPeople -> people_list.list(db) |> result.map_error(PersonRefused)
    NameAdministrator(person_id:) ->
      first_administrator.appoint(db, person_id)
      |> result.replace(person_id <> " is the administrator.")
      |> result.map_error(AdministratorNotNamed)
    Disable(person_id:) ->
      shut_out.disable(db, person_id) |> result.map_error(NotShutOut)
    Enable(person_id:) ->
      people.enable(people.postgres(db), person_id:, by: audit.Installation)
      |> result.replace(
        person_id <> " may sign in now. This gives no role back.",
      )
      |> result.map_error(PersonRefused)
    Erase(person_id:) -> {
      let turns = sessions.postgres_turns(db)
      erase.person(db, turns, person_id, by: audit.Installation)
      |> result.map(fn(count) {
        "erased "
        <> person_id
        <> ": "
        <> int.to_string(count)
        <> " conversations. A running hub removes their disk."
      })
      |> result.map_error(NotErased)
    }
    Spend(detail: Totals) ->
      spending.report(db) |> result.map_error(SpendingFailed)
    Spend(detail: EachTurn) ->
      spending.turns(db) |> result.map_error(SpendingFailed)
    Limits -> spending.limits(db) |> result.map_error(SpendingFailed)
    LimitPerson(id:, micro:, every:) ->
      spending.limit_person(db, id, micro, every)
      |> result.map_error(SpendingFailed)
    LimitTeam(name:, limit_micro:, every:) ->
      spending.limit_team(db, name, limit_micro, every)
      |> result.map_error(SpendingFailed)
    Settle(request_id:, model:, input_tokens:, output_tokens:, cost_micro:) ->
      spending.settle(
        db,
        request_id,
        model,
        input_tokens,
        output_tokens,
        cost_micro,
      )
      |> result.map_error(SpendingFailed)
    AddToTeam(admin_id:, name:, person_id:) ->
      add_to_team(db, admin_id, name, person_id)
    ListActions(after:) ->
      action_log.list(db, after) |> result.map_error(LogNotRead)
    Sandboxes ->
      sessions.sandbox_operations.personal(db)
      |> result.map(string.join(_, "\n"))
      |> result.map_error(SandboxesNotListed)
    Objects -> kept_objects.for_copy(db) |> result.map_error(ObjectsNotListed)
    Maintenance ->
      maintenance.report(db, maintenance.tasks(retention_setting.keep_all))
      |> result.map_error(RunsNotRead)
    RightsNow -> restore.rights_now(db) |> result.map_error(RestoreFailed)
    Restored(rights_file:) ->
      restore.restored(db, rights_file) |> result.map_error(RestoreFailed)
    Import(file:) ->
      platform_import.command(
        db,
        file,
        platform_import.Hub(
          agent: shared.agent,
          chat_overlap_ms: inbox.overlap_ms,
        ),
      )
      |> result.map_error(ImportFailed)
    ImportHermes(person_id:, file:) ->
      hermes.command(db, person_id, file)
      |> result.map_error(ImportFailed)
  }
}

/// Creates the team when there is none and makes the person a member. Whoever
/// has a role in it already keeps that one.
fn add_to_team(
  db: pog.Connection,
  admin_id: String,
  name: String,
  person_id: String,
) -> Result(String, Failure) {
  let added =
    storage.transaction(db, on_failure: Broken, run: fn(tx) {
      join_team(tx, admin_id, name, person_id)
    })
  case added {
    Ok(text) -> Ok(text)
    Error(Broken(failure)) -> Error(NotStored(failure))
    Error(Told(failure)) -> Error(failure)
    // The transaction is gone, and the refusal stays in the log.
    Error(Denied(change)) -> {
      let entry =
        audit.Action(
          actor: audit.Person(admin_id),
          on_behalf_of: None,
          name: change,
          target: "team/" <> name,
          outcome: audit.Denied,
          facts: dict.new(),
        )
      case audit.record_action(db, entry) {
        Ok(Nil) -> Error(NotAllowed)
        Error(failure) -> Error(RefusalNotRecorded(failure))
      }
    }
  }
}

type Stopped {
  Told(Failure)
  Denied(change: String)
  Broken(storage.Failure)
}

/// The refusal of a change of rights; `change` names it in the action log.
fn refused(change: String) -> fn(rights.Refusal) -> Stopped {
  fn(refusal) {
    case refusal {
      rights.Denied -> Denied(change)
      rights.Invalid(_)
      | rights.NotFound
      | rights.TeamExists
      | rights.RoleChanged
      | rights.LastAdministrator
      | rights.AdministratorExists
      | rights.TryAgain
      | rights.Failed(_) -> Told(RightsRefused(refusal))
    }
  }
}

/// The person is checked last: the change holds the lock that `disable` needs to
/// take roles away, so whoever is shut out meanwhile is seen here or loses the
/// role afterwards.
fn join_team(
  tx: pog.Connection,
  admin_id: String,
  name: String,
  person_id: String,
) -> Result(String, Stopped) {
  let store = rights.in_transaction(tx)
  let scope = "team/" <> name
  use exists <- result.try(
    rights.scope_exists(store, scope:)
    |> result.map_error(refused("team.created")),
  )
  use _ <- result.try(case exists {
    True -> Ok(Nil)
    False ->
      rights.create_team(store, team: name, person: admin_id)
      |> result.replace(Nil)
      |> result.map_error(refused("team.created"))
  })
  // Only those who may change the roles see them.
  use changes <- result.try(
    rights.list_roles(store, scope:, person: admin_id)
    |> result.map_error(refused("role.changed")),
  )
  let #(seen, role) =
    changes
    |> list.filter(fn(change) { change.member == person_id })
    |> list.fold(#(0, None), fn(last, change) {
      case change.number > last.0 {
        True -> #(change.number, change.role)
        False -> last
      }
    })
  use joined <- result.try(case role {
    Some(_) -> Ok(person_id <> " belongs to " <> scope <> " already.")
    None ->
      rights.change_role(
        store,
        scope:,
        member: person_id,
        role: Some(rights.Member),
        seen:,
        person: admin_id,
      )
      |> result.replace(person_id <> " is a member of " <> scope <> ".")
      |> result.map_error(refused("role.changed"))
  })
  use active <- result.try(
    people.is_active(people.in_transaction(tx), person_id:)
    |> result.map_error(fn(refusal) { Told(PersonRefused(refusal)) }),
  )
  case active {
    True -> Ok(joined)
    False -> Error(Told(PersonNotActive))
  }
}

/// For the terminal.
pub fn failure_to_string(failure: Failure) -> String {
  case failure {
    NotStored(failure) | LogNotRead(failure) | SandboxesNotListed(failure) ->
      string.inspect(failure)
    PersonRefused(refusal) -> shut_out.person_refusal(refusal)
    NotShutOut(failure) -> shut_out.failure_to_string(failure)
    NotErased(failure) -> erase.failure_to_string(failure)
    PersonNotActive | AdministratorNotNamed(first_administrator.NotActive) ->
      "this person is unknown, waiting, disabled or has to sign in first"
    RightsRefused(refusal) -> string.inspect(refusal)
    AdministratorNotNamed(first_administrator.AdministratorExists) ->
      "there is an administrator already, and only they appoint others"
    AdministratorNotNamed(first_administrator.NoAnswer(detail:)) ->
      "no answer: " <> detail
    AdministratorNotNamed(first_administrator.Defect(detail:)) -> detail
    NotAllowed -> "Denied"
    RefusalNotRecorded(failure) ->
      "Denied, and not recorded: " <> string.inspect(failure)
    SpendingFailed(failure) -> spending.failure_to_string(failure)
    ObjectsNotListed(failure) -> kept_objects.failure_to_string(failure)
    RunsNotRead(failure) -> string.inspect(failure)
    RestoreFailed(failure) -> restore.failure_to_string(failure)
    ImportFailed(failure) -> platform_import.failure_to_string(failure)
  }
}
