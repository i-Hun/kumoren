//// The commands for limits, spend and teams on a real database.

import gleam/int
import gleam/option.{None, Some}
import gleam/string
import hub/company_people
import hub/context
import hub/operator.{AddToTeam, LimitPerson, LimitTeam, Limits, Settle, Spend}
import hub/spend_limits
import hub/support
import pog
import rights
import usage

/// A sent request of 100 microdollars that counts for these accounts.
fn sent(db: pog.Connection, shares: List(String)) -> String {
  let store = usage.postgres(db)
  let id = support.fresh("r")
  let assert Ok(Nil) = context.set_budget(db, support.configuration())
  let assert Ok(_) =
    usage.reserve(
      store,
      request_id: id,
      turn_id: "turn-" <> id,
      account: context.account,
      period: context.period,
      route: "route-" <> id,
      request_digest: "digest",
      price_version: "test-1",
      maximum_micro: 100,
      turn_limit_micro: 1000,
      turn_request_limit: 10,
      shares:,
    )
  let assert Ok(Nil) = usage.mark_sent(store, request_id: id)
  id
}

fn printed(db: pog.Connection, command: operator.Command) -> String {
  let assert Ok(text) = operator.run(db, command)
  text
}

pub fn limits_are_set_listed_and_removed_test() -> Nil {
  use db <- support.with_database
  let person = company_people.someone(db, "Lee").id
  let _ = printed(db, LimitPerson(person, Some(500), spend_limits.Never))
  assert string.contains(
    printed(db, Limits),
    "person/" <> person <> "  all  500",
  )
  let _ = printed(db, LimitPerson(person, None, spend_limits.Never))
  assert !string.contains(printed(db, Limits), person)
  let assert Error(_) =
    operator.run(db, LimitPerson("nobody", Some(1), spend_limits.Never))
  let assert Error(_) =
    operator.run(db, LimitTeam("never-created", Some(1), spend_limits.Never))
  let assert Error(_) =
    operator.run(db, LimitPerson(person, Some(-1), spend_limits.Never))
  Nil
}

pub fn a_team_is_made_and_nobody_is_demoted_test() -> Nil {
  use db <- support.with_database
  let person = company_people.someone(db, "Kim").id
  use admin <- company_people.with_administrator(db)
  let name = "ops-" <> int.to_string(int.random(1_000_000_000))
  let team = "team/" <> name
  let assert Error(_) = operator.run(db, AddToTeam(admin, name, "nobody"))
  let assert Error(_) = operator.run(db, AddToTeam(person, name, person))
  let _ = printed(db, AddToTeam(admin, name, person))
  let _ = printed(db, AddToTeam(admin, name, person))
  let store = rights.postgres(db)
  assert rights.check(store, person:, action: rights.Write, scope: team)
    == Ok(Nil)

  let assert Ok(_) =
    rights.change_role(
      store,
      scope: team,
      member: person,
      role: Some(rights.Lead),
      seen: 1,
      person: admin,
    )
  let _ = printed(db, AddToTeam(admin, name, person))
  assert rights.check(store, person:, action: rights.Publish, scope: team)
    == Ok(Nil)

  let _ = printed(db, LimitTeam(name, Some(900), spend_limits.Never))
  assert string.contains(printed(db, Limits), team <> "  all  900")
}

pub fn an_unknown_outcome_is_shown_and_settled_once_test() -> Nil {
  use db <- support.with_database
  let person = company_people.someone(db, "Sam\n\u{1b}[2J").id
  let team = "t" <> int.to_string(int.random(1_000_000_000))
  let id = sent(db, ["person/" <> person, "team/" <> team])

  let report = printed(db, Spend(detail: operator.Totals))
  assert string.contains(report, person <> "  \"Sam\\n")
  assert !string.contains(report, "\u{1b}")
  assert string.contains(report, "  1  0  100")
  assert string.contains(report, team <> "  1  0  100")
  assert string.contains(report, "route-" <> id <> "  1  0  100")
  assert string.contains(report, id <> "  turn-" <> id)
  assert string.contains(
    printed(db, Spend(detail: operator.EachTurn)),
    "turn-" <> id <> "  1  0  100",
  )

  let model = "model-" <> id
  let settle = Settle(id, model, 10, 5, 40)
  assert string.contains(printed(db, settle), "charged 40")
  assert string.contains(printed(db, settle), "nothing was charged again")
  let assert Error(_) = operator.run(db, Settle(id, model, 10, 5, 41))
  let assert Error(_) = operator.run(db, Settle("unknown", model, 10, 5, 40))

  let report = printed(db, Spend(detail: operator.Totals))
  assert string.contains(report, team <> "  1  40  0")
  assert string.contains(report, model <> "  1  40  0")
  assert !string.contains(report, id <> "  turn-" <> id)
}

pub fn the_commands_of_spend_are_read_whole_test() -> Nil {
  assert operator.parse(["spend"]) == Ok(Spend(detail: operator.Totals))
  assert operator.parse(["spend", "turns"])
    == Ok(Spend(detail: operator.EachTurn))
  assert operator.parse(["limits"]) == Ok(Limits)
  assert operator.parse(["limit", "person", "p", "7"])
    == Ok(LimitPerson("p", Some(7), spend_limits.Never))
  assert operator.parse(["limit", "team", "ops", "none"])
    == Ok(LimitTeam("ops", None, spend_limits.Never))
  assert operator.parse(["limit", "team", "ops", "much"])
    == Error(operator.NotANumber("much"))
  assert operator.parse(["settle", "r", "m", "1", "2", "3"])
    == Ok(Settle("r", "m", 1, 2, 3))
  assert operator.parse(["settle", "r", "m", "1", "2", "x"])
    == Error(operator.NotANumber("x"))
  assert operator.parse(["team", "a", "ops", "p"])
    == Ok(AddToTeam("a", "ops", "p"))
}
