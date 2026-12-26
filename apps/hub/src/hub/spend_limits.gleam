//// The limits of people and teams as a person reads and changes them, and the
//// warning before one is reached. Only an administrator changes a limit; a lead
//// sees that of their team (ADR-0105). A change and its entry in the action log
//// are stored together. A person or a team may have three limits: of all time,
//// of each day and of each month, both of UTC (ADR-0116).

import audit
import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/record
import hub/spend_report_view.{type Sees}
import limit_windows
import people.{type Person}
import rights
import storage
import usage

/// From this part of a limit on, in percent, its owner is warned.
const warn_from = 80

pub type Kind {
  OfPerson
  OfTeam
}

/// How often a limit starts over.
pub type Every {
  Never
  Day
  Month
}

/// The limit of one window and what is used of it now.
pub type Amount {
  Amount(limit_micro: Option(Int), used_micro: Int)
}

pub type Limit {
  Limit(
    kind: Kind,
    /// The id of the person or the name of the team.
    id: String,
    name: String,
    ever: Amount,
    day: Amount,
    month: Amount,
  )
}

/// Whose limit is near.
pub type Whose {
  OwnLimit
  TeamLimit(name: String)
  /// The budget of everything, for an administrator.
  InstallationLimit
}

pub type State {
  Near
  Reached
}

pub type Warning {
  Warning(whose: Whose, every: Every, state: State)
}

/// Why no limit was read or changed.
pub type Failure {
  /// Only an administrator changes a limit.
  Forbidden
  UnknownPerson
  UnknownTeam
  Rights(rights.Refusal)
  People(people.Refusal)
  Money(usage.Refusal)
  Database(storage.Failure)
}

/// The limits that the person may see, and whether they may change them.
pub fn list(
  context: Context,
  person: Person,
) -> Result(#(Bool, List(Limit)), Failure) {
  use seen <- result.try(
    spend_report_view.sees(context, person) |> result.map_error(Rights),
  )
  use names <- result.try(
    spend_report_view.names(context) |> result.map_error(People),
  )
  let persons = case seen.company {
    True ->
      dict.to_list(names)
      |> list.sort(fn(a, b) { string.compare(a.1, b.1) })
    False -> [
      #(person.id, dict.get(names, person.id) |> result.unwrap(person.name)),
    ]
  }
  let persons =
    list.map(persons, fn(one) { #(OfPerson, "person/" <> one.0, one.0, one.1) })
  let teams =
    list.map(seen.teams, fn(team) { #(OfTeam, "team/" <> team, team, team) })
  let shown = list.append(persons, teams)
  use amounts <- result.map(amounts(context, list.map(shown, fn(one) { one.1 })))
  let limits =
    list.map(shown, fn(one) {
      let #(kind, account, id, name) = one
      let of = fn(every) {
        amount(amounts, account, period_of(every, context.period))
      }
      Limit(kind, id, name, of(Never), of(Day), of(Month))
    })
  #(seen.company, limits)
}

/// The three windows of each of these accounts.
fn amounts(
  context: Context,
  accounts: List(String),
) -> Result(Dict(#(String, String), Amount), Failure) {
  limit_windows.read(context.db, accounts, context.period)
  |> result.map_error(Database)
  |> result.map(fn(windows) {
    list.map(windows, fn(window) {
      #(
        #(window.account, window.window),
        Amount(window.limit_micro, window.used_micro),
      )
    })
    |> dict.from_list
  })
}

fn amount(
  amounts: Dict(#(String, String), Amount),
  account: String,
  window: String,
) -> Amount {
  dict.get(amounts, #(account, window))
  |> result.unwrap(Amount(None, 0))
}

/// The period under which a limit is stored.
pub fn period_of(every: Every, period: String) -> String {
  case every {
    Never -> period
    Day -> limit_windows.day
    Month -> limit_windows.month
  }
}

/// The limits that stop this person, or will soon. It names no amounts: a member
/// does not see what their team spent.
pub fn warnings(
  context: Context,
  person: Person,
  seen: Sees,
) -> Result(List(Warning), Failure) {
  use scopes <- result.try(
    context.conversations.scopes(person.id) |> result.map_error(Rights),
  )
  let accounts = [
    #("person/" <> person.id, OwnLimit),
    ..list.filter_map(scopes, fn(scope) {
      case scope {
        "team/" <> name -> Ok(#(scope, TeamLimit(name)))
        _ -> Error(Nil)
      }
    })
  ]
  use amounts <- result.try(amounts(
    context,
    list.map(accounts, fn(account) { account.0 }),
  ))
  use installation <- result.map(case seen.company {
    False -> Ok([])
    True ->
      usage.budget(context.db, context.account, context.period)
      |> result.map_error(Database)
      |> result.map(fn(budget) {
        case budget {
          Some(usage.Budget(limit_micro:, reserved_micro:, settled_micro:)) ->
            warning(
              InstallationLimit,
              Never,
              limit_micro,
              reserved_micro + settled_micro,
            )
          None -> []
        }
      })
  })
  list.flat_map(accounts, fn(account) {
    use every <- list.flat_map([Never, Day, Month])
    let found = amount(amounts, account.0, period_of(every, context.period))
    case found.limit_micro {
      Some(limit) -> warning(account.1, every, limit, found.used_micro)
      None -> []
    }
  })
  |> list.append(installation)
}

fn warning(whose: Whose, every: Every, limit: Int, used: Int) -> List(Warning) {
  case used >= limit, used * 100 >= limit * warn_from {
    True, _ -> [Warning(whose, every, Reached)]
    False, True -> [Warning(whose, every, Near)]
    False, False -> []
  }
}

/// `None` removes the limit.
pub fn set(
  context: Context,
  person: Person,
  kind: Kind,
  id: String,
  every: Every,
  limit_micro: Option(Int),
) -> Result(Nil, Failure) {
  let outcome = store(context, person, kind, id, every, limit_micro)
  case outcome {
    Error(Forbidden) -> {
      let who = audit.Person(person.id)
      let target = case kind {
        OfPerson -> "person"
        OfTeam -> "team"
      }
      record.keep(
        context,
        record.action(who, None, "limit.set", target, audit.Denied),
      )
    }
    Ok(Nil)
    | Error(UnknownPerson)
    | Error(UnknownTeam)
    | Error(Rights(_))
    | Error(People(_))
    | Error(Money(_))
    | Error(Database(_)) -> Nil
  }
  outcome
}

fn store(
  context: Context,
  person: Person,
  kind: Kind,
  id: String,
  every: Every,
  limit_micro: Option(Int),
) -> Result(Nil, Failure) {
  let period = period_of(every, context.period)
  use tx <- storage.transaction(context.db, on_failure: Database)
  let store = rights.in_transaction(tx)
  use managed <- result.try(
    rights.management(store, person: person.id) |> result.map_error(Rights),
  )
  use _ <- result.try(case managed.team_creation {
    rights.Permitted -> Ok(Nil)
    rights.NotPermitted -> Error(Forbidden)
  })
  use account <- result.try(case kind {
    OfPerson -> {
      // Read in this transaction: a second connection could wait for this one.
      use everybody <- result.try(
        people.everybody(people.in_transaction(tx))
        |> result.map_error(People),
      )
      case list.any(everybody, fn(listed) { listed.person.id == id }) {
        True -> Ok("person/" <> id)
        False -> Error(UnknownPerson)
      }
    }
    OfTeam -> {
      use exists <- result.try(
        rights.scope_exists(store, scope: "team/" <> id)
        |> result.map_error(Rights),
      )
      case exists {
        True -> Ok("team/" <> id)
        False -> Error(UnknownTeam)
      }
    }
  })
  use _ <- result.try(
    usage.set_limit(
      usage.limits_in(usage.postgres(context.db), tx),
      account:,
      period:,
      limit_micro:,
    )
    |> result.map_error(Money),
  )
  let #(name, facts) = case limit_micro {
    Some(limit) -> #("limit.set", [#("limit_micro", audit.Number(limit))])
    None -> #("limit.removed", [])
  }
  let entry =
    record.action(audit.Person(person.id), None, name, account, audit.Done)
  audit.record_action(
    tx,
    audit.Action(
      ..entry,
      facts: dict.from_list([#("period", audit.Code(period)), ..facts]),
    ),
  )
  |> result.map_error(Database)
}
