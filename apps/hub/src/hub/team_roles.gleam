//// Team roles as a person manages them through the public API.
//// `packages/rights` alone decides who may see and change them: the signed-in
//// person is passed on as the actor, and whoever may not manage a team gets the
//// answer of a team that does not exist.

import api_keys
import audit
import gleam/bool
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/order
import gleam/result
import gleam/string
import gleam/time/timestamp.{type Timestamp}
import hub/context.{type Context}
import hub/record
import people.{type Person}
import rights
import storage
import wisp

/// `seen` is the number of the last change of this person, for the form.
pub type Member {
  Member(id: String, name: String, role: rights.Role, seen: Int)
}

/// An active person without a role in the team.
pub type Candidate {
  Candidate(id: String, name: String, seen: Int)
}

/// A role that was given or changed. `role` is `None` when it was taken away.
pub type Change {
  Change(at: Timestamp, by: String, member: String, role: Option(rights.Role))
}

/// The people of a team, whom it may add, and every change so far.
pub type Roster {
  Roster(
    members: List(Member),
    candidates: List(Candidate),
    history: List(Change),
  )
}

/// Why the members of a team were not given.
pub type Unread {
  Hidden(rights.Refusal)
  Nameless(people.Refusal)
  /// The entry about the reading was not written, so nothing is told.
  NotRecorded
}

/// Why a change of a role was not made.
pub type Unchanged {
  Rights(rights.Refusal)
  People(people.Refusal)
  /// Unknown, waiting, disabled or has to sign in first.
  NotActive
  Database(storage.Failure)
}

/// The teams that the person may manage, and whether they may create one.
pub fn management(
  ctx: Context,
  person: Person,
) -> Result(rights.Management, rights.Refusal) {
  rights.management(rights.postgres(ctx.db), person: person.id)
}

/// The new team starts empty, also for its creator.
pub fn create(
  ctx: Context,
  person: Person,
  name: String,
) -> Result(Nil, rights.Refusal) {
  rights.create_team(rights.postgres(ctx.db), team: name, person: person.id)
  |> result.replace(Nil)
}

/// The reading is recorded, a refused one too.
pub fn read(
  ctx: Context,
  person: Person,
  name: String,
) -> Result(Roster, Unread) {
  // The roles come first: nobody's name is read for whoever may not see them.
  case
    rights.list_roles(
      rights.postgres(ctx.db),
      scope: "team/" <> name,
      person: person.id,
    )
  {
    Error(refusal) -> {
      record_refusal(ctx, person, "team.read", refusal)
      Error(Hidden(refusal))
    }
    Ok(changes) -> {
      // Nothing is given before the entry is written.
      let entry = entry(person, "team.read", "team/" <> name, audit.Allowed)
      case ctx.record(entry), people.everybody(ctx.people) {
        Ok(Nil), Ok(everybody) -> Ok(roster(changes, everybody))
        Ok(Nil), Error(refusal) -> Error(Nameless(refusal))
        Error(failure), _ -> {
          wisp.log_error("access not recorded: " <> string.inspect(failure))
          Error(NotRecorded)
        }
      }
    }
  }
}

/// `seen` is the number of the last change of this person that the caller was
/// shown: a change on top of a newer one is refused.
pub fn change(
  ctx: Context,
  person: Person,
  name: String,
  member: String,
  role: Option(rights.Role),
  seen: Int,
) -> Result(Nil, Unchanged) {
  let changed = apply(ctx, person, name, member, role, seen)
  case changed {
    // The change ran in the transaction of this request, which is gone.
    Error(Rights(refusal)) ->
      record_refusal(ctx, person, "role.changed", refusal)
    Ok(Nil) | Error(People(_)) | Error(NotActive) | Error(Database(_)) -> Nil
  }
  changed
}

/// The name in the path is the text of the caller and is not kept.
fn record_refusal(
  ctx: Context,
  person: Person,
  action: String,
  refusal: rights.Refusal,
) -> Nil {
  case refusal {
    rights.NotFound | rights.Denied | rights.Invalid(_) ->
      record.keep(ctx, entry(person, action, "team", audit.Denied))
    rights.TeamExists
    | rights.RoleChanged
    | rights.LastAdministrator
    | rights.AdministratorExists
    | rights.TryAgain
    | rights.Failed(_) -> Nil
  }
}

fn entry(
  person: Person,
  action: String,
  target: String,
  outcome: audit.Outcome,
) -> audit.Action {
  record.action(audit.Person(person.id), None, action, target, outcome)
}

fn roster(
  changes: List(rights.RoleChange),
  everybody: List(people.Listed),
) -> Roster {
  let names =
    everybody
    |> list.map(fn(listed) { #(listed.person.id, label(listed.person)) })
    |> dict.from_list
  let called = fn(id) { dict.get(names, id) |> result.unwrap(id) }
  // The changes come by member and number, so the last one of a member stays.
  let last =
    changes
    |> list.map(fn(change) { #(change.member, change) })
    |> dict.from_list
  // The principal of a key is no person whom a lead could let in again. Their
  // keys are on a page of their own.
  let members =
    dict.values(last)
    |> list.filter(fn(change) {
      result.is_error(api_keys.key_of_principal(change.member))
    })
    |> list.filter_map(fn(change) {
      case change.role {
        Some(role) ->
          Ok(Member(
            id: change.member,
            name: called(change.member),
            role:,
            seen: change.number,
          ))
        None -> Error(Nil)
      }
    })
    |> list.sort(fn(a, b) { string.compare(a.name, b.name) })
  let candidates =
    list.filter_map(everybody, fn(listed) {
      let id = listed.person.id
      let #(seen, role) = case dict.get(last, id) {
        Ok(change) -> #(change.number, change.role)
        Error(Nil) -> #(0, None)
      }
      case listed.status == people.Active && role == None {
        True -> Ok(Candidate(id:, name: called(id), seen:))
        False -> Error(Nil)
      }
    })
  let history =
    changes
    |> list.sort(fn(a, b) {
      timestamp.compare(a.changed_at, b.changed_at)
      |> order.break_tie(int.compare(a.number, b.number))
    })
    |> list.map(fn(change) {
      Change(
        at: change.changed_at,
        by: called(change.changed_by),
        member: called(change.member),
        role: change.role,
      )
    })
  Roster(members:, candidates:, history:)
}

/// People choose their names, and two may choose the same one.
pub fn label(person: people.Person) -> String {
  person.name <> " (" <> string.slice(person.id, 0, 8) <> ")"
}

/// The change and the check of the person in one transaction. The check comes
/// second: the change holds the lock that `disable` needs to take roles away, so
/// whoever is shut out meanwhile is seen here or loses the role afterwards.
fn apply(
  ctx: Context,
  person: Person,
  name: String,
  member: String,
  role: Option(rights.Role),
  seen: Int,
) -> Result(Nil, Unchanged) {
  use tx <- storage.transaction(ctx.db, on_failure: Database)
  use _ <- result.try(
    rights.change_role(
      rights.in_transaction(tx),
      scope: "team/" <> name,
      member:,
      role:,
      seen:,
      person: person.id,
    )
    |> result.map_error(Rights),
  )
  // A role may be taken away from anybody.
  use <- bool.guard(when: role == None, return: Ok(Nil))
  use active <- result.try(
    people.is_active(people.in_transaction(tx), person_id: member)
    |> result.map_error(People),
  )
  case active {
    True -> Ok(Nil)
    False -> Error(NotActive)
  }
}
