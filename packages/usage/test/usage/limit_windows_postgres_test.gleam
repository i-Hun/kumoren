//// Limits of a day and of a month, on a real PostgreSQL.

import audit
import gleam/dict
import gleam/list
import gleam/option.{None, Some}
import limit_windows.{Window}
import pog
import usage
import usage/db
import usage/sql

const period = "all"

fn budgeted(store: usage.Store) -> String {
  let account = db.fresh("a")
  let assert Ok(Nil) =
    usage.set_budget(store, account:, period:, limit_micro: 1_000_000)
  account
}

fn limit(
  store: usage.Store,
  person: String,
  window: String,
  limit_micro: Int,
) -> Nil {
  let assert Ok(Nil) =
    usage.set_limit(
      store,
      account: person,
      period: window,
      limit_micro: Some(limit_micro),
    )
  Nil
}

fn spend(
  store: usage.Store,
  account: String,
  person: String,
  maximum_micro: Int,
) -> Result(usage.Outcome, usage.Refusal) {
  db.reserve_shared(store, db.fresh("r"), account, [person], maximum_micro)
}

/// A request of some days ago, written as the hub would have then.
fn spent_before(
  connection: pog.Connection,
  account: String,
  person: String,
  days: Int,
  maximum_micro: Int,
) -> String {
  let request = db.fresh("r")
  let turn = "turn-" <> request
  let assert Ok(_) = sql.insert_past_turn(connection, turn)
  let assert Ok(_) =
    sql.insert_past_reservation(
      connection,
      request,
      turn,
      account,
      days,
      maximum_micro,
    )
  let assert Ok(_) = sql.insert_past_share(connection, request, person)
  // Its journal, which a later step of the request writes on.
  let assert Ok(Nil) =
    audit.record(
      connection,
      audit.Event(turn_id: turn, kind: "usage.reserved", facts: dict.new()),
    )
  request
}

fn kept(
  connection: pog.Connection,
  person: String,
  window: String,
  days_ago: Int,
) -> Int {
  let assert Ok(pog.Returned(rows: [row], ..)) =
    sql.read_window_total(connection, person, window, days_ago)
  row.used_micro
}

pub fn each_window_stops_on_its_own_test() -> Nil {
  use connection <- db.with_db
  let store = usage.postgres(connection)
  let account = budgeted(store)
  let person = db.fresh("person/p")
  limit(store, person, limit_windows.day, 200)
  limit(store, person, limit_windows.month, 1000)
  let assert Ok(usage.Done) = spend(store, account, person, 200)
  assert spend(store, account, person, 1) == Error(usage.LimitReached(person))
  assert usage.exhausted(connection, account:, period:, shares: [person])
    == Ok(True)

  // A higher limit of the day leaves that of the month.
  limit(store, person, limit_windows.day, 5000)
  assert usage.exhausted(connection, account:, period:, shares: [person])
    == Ok(False)
  let assert Ok(usage.Done) = spend(store, account, person, 800)
  assert spend(store, account, person, 1) == Error(usage.LimitReached(person))
  // The refused requests counted nowhere.
  assert limit_windows.read(connection, [person], period)
    == Ok([
      Window(person, period, None, 1000),
      Window(person, "day", Some(5000), 1000),
      Window(person, "month", Some(1000), 1000),
    ])
}

pub fn a_limit_starts_over_with_the_next_day_and_month_test() -> Nil {
  use connection <- db.with_db
  let store = usage.postgres(connection)
  let account = budgeted(store)
  let person = db.fresh("person/p")
  // Yesterday spent the whole limit of a day, and long ago that of a month.
  let _ = spent_before(connection, account, person, 1, 300)
  let _ = spent_before(connection, account, person, 40, 5000)
  limit(store, person, limit_windows.day, 300)
  limit(store, person, limit_windows.month, 1000)
  let assert Ok(usage.Done) = spend(store, account, person, 300)
  assert spend(store, account, person, 1) == Error(usage.LimitReached(person))
  assert kept(connection, person, "day", 1) == 300
  assert kept(connection, person, "day", 40) == 5000
  assert kept(connection, person, "month", 40) == 5000

  // The limit that never starts over counts all of it.
  limit(store, person, limit_windows.day, 1_000_000)
  limit(store, person, period, 5600)
  assert spend(store, account, person, 1) == Error(usage.LimitReached(person))
}

pub fn a_late_settlement_counts_in_the_day_of_its_request_test() -> Nil {
  use connection <- db.with_db
  let store = usage.postgres(connection)
  let account = budgeted(store)
  let person = db.fresh("person/p")
  let late = spent_before(connection, account, person, 40, 500)
  let assert Ok(Nil) = db.mark_sent(store, late)
  let assert Ok(usage.Done) = db.settle(store, late, 70)
  assert kept(connection, person, "day", 40) == 70
  assert kept(connection, person, "month", 40) == 70
  assert kept(connection, person, "day", 0) == 0
  assert kept(connection, person, "month", 0) == 0
  let assert Ok(drift) = usage.drift(connection)
  assert list.filter(drift, fn(one) { one.account == person }) == []
}

pub fn requests_at_the_same_time_stay_within_the_limit_of_a_day_test() -> Nil {
  use connection <- db.with_db
  let store = usage.postgres(connection)
  let account = budgeted(store)
  let person = db.fresh("person/p")
  limit(store, person, limit_windows.day, 500)
  let answers =
    db.at_once(
      list.map(db.numbers(12), fn(_) {
        fn() { spend(store, account, person, 100) }
      }),
    )
  assert list.count(answers, fn(answer) { answer == Ok(usage.Done) }) == 5
  assert list.count(answers, fn(answer) {
      answer == Error(usage.LimitReached(person))
    })
    == 7
  assert kept(connection, person, "day", 0) == 500
}
