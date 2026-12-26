//// The module through its public file on a real PostgreSQL. `DATABASE_URL` must
//// point at a disposable database with every migration applied.

import envoy
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import pog
import storage
import trigger_events
import triggers

/// 2026-01-01 00:00:00 UTC.
const new_year = 1_767_225_600

const hour = 3600

fn with_db(run: fn(pog.Connection) -> Nil) -> Nil {
  let assert Ok(address) = envoy.get("DATABASE_URL")
  let assert Ok(config) =
    storage.pool(process.new_name("test_pool"), address, 4)
  let assert Ok(started) = pog.start(config)
  run(started.data)
  process.send_exit(started.pid)
}

/// Fires until nothing is due: one pass takes at most a hundred.
fn fire(db: pog.Connection, now: Int) -> Nil {
  let assert Ok(added) = triggers.fire(db, now:)
  case added {
    0 -> Nil
    _ -> fire(db, now)
  }
}

/// Leaves nothing that a later test would find due.
fn clear(db: pog.Connection, person: String) -> Nil {
  let assert Ok(all) = triggers.of_person(db, person)
  list.each(all, fn(trigger) {
    let assert Ok(True) = triggers.remove(db, person, trigger.id)
  })
}

fn person() -> String {
  "p" <> int.to_string(int.random(1_000_000_000))
}

fn draft(plan: triggers.Plan) -> triggers.Draft {
  triggers.draft(
    None,
    "Report",
    "Which orders are late?",
    None,
    plan,
    None,
    triggers.kept,
  )
}

fn waiting(db: pog.Connection, id: String) -> List(triggers.Waiting) {
  let assert Ok(found) = triggers.waiting(db)
  list.filter(found, fn(run) { run.trigger_id == id })
}

fn next_at(db: pog.Connection, person: String) -> Option(Int) {
  let assert Ok([trigger]) = triggers.of_person(db, person)
  trigger.next_at
}

pub fn a_single_time_runs_once_test() -> Nil {
  use db <- with_db
  let person = person()
  let assert Ok(id) =
    triggers.create(
      db,
      person,
      draft(triggers.once(new_year + hour)),
      now: new_year,
    )
  fire(db, new_year)
  assert waiting(db, id) == []
  fire(db, new_year + hour)
  fire(db, new_year + hour + 1)
  let assert [run] = waiting(db, id)
  assert run.planned_at == new_year + hour
  assert run.planned_wall == "2026-01-01 01:00"
  assert next_at(db, person) == None
  let assert Ok(Nil) = triggers.end(db, run, triggers.Sent("c1"), None)
  // What has ended stays as it ended.
  let assert Ok(Nil) = triggers.end(db, run, triggers.Refused("later"), None)
  assert waiting(db, id) == []
  let assert Ok([past]) = triggers.history(db, person, id)
  assert past.outcome == Some(triggers.Sent("c1"))
  assert triggers.history(db, "somebody", id) == Ok([])
  clear(db, person)
}

pub fn after_a_time_without_a_hub_it_runs_once_test() -> Nil {
  use db <- with_db
  let person = person()
  let assert Ok(id) =
    triggers.create(
      db,
      person,
      draft(triggers.cron("0 * * * *", "UTC")),
      now: new_year,
    )
  assert next_at(db, person) == Some(new_year + hour)
  fire(db, new_year + 5 * hour + 60)
  let assert [_] = waiting(db, id)
  assert next_at(db, person) == Some(new_year + 6 * hour)
  clear(db, person)
}

pub fn the_clock_of_the_zone_counts_across_its_changes_test() -> Nil {
  use db <- with_db
  let person = person()
  // Berlin skips 02:30 on 2026-03-29: it starts at 03:30, 01:30 UTC.
  let before = 1_774_661_400
  let assert Ok(id) =
    triggers.create(
      db,
      person,
      draft(triggers.cron("30 2 * * *", "Europe/Berlin")),
      now: before,
    )
  assert next_at(db, person) == Some(1_774_747_800)
  fire(db, 1_774_747_800)
  let assert [run] = waiting(db, id)
  assert run.planned_wall == "2026-03-29 03:30"
  assert next_at(db, person) == Some(1_774_830_600)
  clear(db, person)
}

pub fn what_cannot_start_is_refused_test() -> Nil {
  use db <- with_db
  let make = fn(plan) {
    triggers.create(db, person(), draft(plan), now: new_year)
  }
  assert make(triggers.once(new_year))
    == Error(triggers.Invalid(triggers.never_starts))
  assert make(triggers.cron("often", "UTC"))
    == Error(triggers.Invalid(triggers.invalid_expression))
  assert make(triggers.cron("a b c d e", "UTC"))
    == Error(triggers.Invalid(triggers.invalid_expression))
  assert make(triggers.cron("@reboot", "UTC"))
    == Error(triggers.Invalid(triggers.invalid_expression))
  assert make(triggers.cron("0 0 31 2 *", "UTC"))
    == Error(triggers.Invalid(triggers.invalid_expression))
  assert make(triggers.cron("@daily", "Mars/Base"))
    == Error(triggers.Invalid(triggers.unknown_zone))
}

pub fn pause_and_removal_stop_what_waits_test() -> Nil {
  use db <- with_db
  let person = person()
  let assert Ok(id) =
    triggers.create(
      db,
      person,
      draft(triggers.cron("0 * * * *", "UTC")),
      now: new_year,
    )
  fire(db, new_year + hour)
  assert triggers.pause(db, "somebody", id) == Ok(False)
  assert triggers.pause(db, person, id) == Ok(True)
  assert waiting(db, id) == []
  fire(db, new_year + 3 * hour)
  assert waiting(db, id) == []
  // What passed while paused does not start.
  assert triggers.resume(db, person, id, now: new_year + 3 * hour) == Ok(Nil)
  assert next_at(db, person) == Some(new_year + 4 * hour)
  assert triggers.remove(db, person, id) == Ok(True)
  assert triggers.remove(db, person, id) == Ok(True)
  assert triggers.of_person(db, person) == Ok([])
  assert triggers.pause(db, person, id) == Ok(False)
  let assert Ok([first]) = triggers.history(db, person, id)
  assert first.outcome == Some(triggers.Refused("stopped"))
  assert triggers.resume(db, person, id, now: new_year)
    == Error(triggers.Unknown)
  clear(db, person)
}

pub fn a_person_has_a_limit_of_triggers_test() -> Nil {
  use db <- with_db
  let person = person()
  let make = fn() {
    triggers.create(
      db,
      person,
      draft(triggers.cron("@daily", "UTC")),
      now: new_year,
    )
  }
  list.repeat(Nil, triggers.per_person)
  |> list.each(fn(_) {
    let assert Ok(_) = make()
  })
  assert make() == Error(triggers.TooMany)
  clear(db, person)
}

pub fn hubs_that_fire_at_once_add_one_run_test() -> Nil {
  use db <- with_db
  let person = person()
  let assert Ok(id) =
    triggers.create(
      db,
      person,
      draft(triggers.cron("0 * * * *", "UTC")),
      now: new_year,
    )
  let done = process.new_subject()
  list.repeat(Nil, 8)
  |> list.each(fn(_) {
    process.spawn(fn() {
      process.send(done, triggers.fire(db, now: new_year + hour))
    })
  })
  list.repeat(Nil, 8)
  |> list.each(fn(_) {
    let assert Ok(Ok(_)) = process.receive(done, within: 10_000)
  })
  let assert [_] = waiting(db, id)
  clear(db, person)
}

pub fn an_event_is_taken_once_and_not_while_paused_test() -> Nil {
  use db <- with_db
  let person = person()
  let plan = triggers.event(triggers.token("x-token"), None)
  let assert Ok(id) = triggers.create(db, person, draft(plan), now: new_year)
  let master = "a secret of the installation, long enough"
  let headers = [#("x-token", trigger_events.secret(master, id))]
  let send = fn(body: String) {
    let event = trigger_events.incoming(id, headers, <<body:utf8>>)
    trigger_events.receive(db, master:, event:, now: new_year)
  }
  assert send("disk full") == Ok(trigger_events.Accepted)
  assert send("disk full") == Ok(trigger_events.Repeated)
  let assert [run] = waiting(db, id)
  assert run.event == Some("disk full")
  // A pass of the clock adds nothing to a trigger of events.
  fire(db, new_year + 100 * hour)
  let assert Ok([_]) = triggers.history(db, person, id)
  assert triggers.pause(db, person, id) == Ok(True)
  assert send("disk empty") == Error(trigger_events.TriggerPaused)
  assert triggers.resume(db, person, id, now: new_year) == Ok(Nil)
  assert send("disk empty") == Ok(trigger_events.Accepted)
  assert triggers.remove(db, person, id) == Ok(True)
  assert send("disk gone") == Error(trigger_events.Unauthorized)
}

pub fn a_narrowed_trigger_keeps_its_filter_and_leaves_other_events_test() -> Nil {
  use db <- with_db
  let person = person()
  let only = triggers.only("action", ["opened", "reopened"])
  let plan = triggers.event(triggers.token("x-token"), Some(only))
  let assert Ok(id) = triggers.create(db, person, draft(plan), now: new_year)
  let assert Ok([stored]) = triggers.of_person(db, person)
  assert stored.plan == plan
  let master = "a secret of the installation, long enough"
  let headers = [#("x-token", trigger_events.secret(master, id))]
  let send = fn(body: String) {
    let event = trigger_events.incoming(id, headers, <<body:utf8>>)
    trigger_events.receive(db, master:, event:, now: new_year)
  }
  assert send("{\"action\":\"closed\"}") == Ok(trigger_events.Ignored)
  assert waiting(db, id) == []
  assert send("{\"action\":\"reopened\"}") == Ok(trigger_events.Accepted)
  let assert [_] = waiting(db, id)
  clear(db, person)
}

pub fn a_filter_needs_a_field_and_a_value_test() -> Nil {
  use db <- with_db
  let person = person()
  let make = fn(field, values) {
    let only = Some(triggers.only(field, values))
    let plan = triggers.event(triggers.standard, only)
    triggers.create(db, person, draft(plan), now: new_year)
  }
  let refused = Error(triggers.Invalid(triggers.invalid_filter))
  assert make("", ["a"]) == refused
  assert make("a..b", ["a"]) == refused
  assert make("action", []) == refused
  assert make("action", [""]) == refused
  assert make("action", list.repeat("a", 21)) == refused
  clear(db, person)
}

pub fn a_bound_run_with_a_script_is_found_by_its_session_test() -> Nil {
  use db <- with_db
  let person = person()
  let base = draft(triggers.once(new_year + hour))
  let assert Ok(id) =
    triggers.create(
      db,
      person,
      triggers.draft(
        None,
        "Disk",
        "Why is it full?",
        None,
        base.plan,
        Some("./check-disk"),
        triggers.kept,
      ),
      now: new_year,
    )
  fire(db, new_year + hour)
  let assert [run] = waiting(db, id)
  assert run.script == Some("./check-disk")
  let session = "s-" <> person
  assert triggers.scripts(db, session) == Ok([])
  let assert Ok(Nil) =
    triggers.bind(db, run.trigger_id, run.slot, session, "the message")
  let key = triggers.message_key(id, run.slot)
  assert triggers.scripts(db, session)
    == Ok([#(#(key, "the message"), "./check-disk")])
  clear(db, person)
}

pub fn the_delivery_of_a_run_is_kept_with_it_test() -> Nil {
  use db <- with_db
  let person = person()
  let draft =
    triggers.draft(
      None,
      "News",
      "Anything new?",
      None,
      triggers.once(new_year + hour),
      None,
      triggers.chat_if_news,
    )
  let assert Ok(id) = triggers.create(db, person, draft, now: new_year)
  fire(db, new_year + hour)
  let assert [run] = waiting(db, id)
  assert run.report == triggers.chat_if_news
  let assert Ok(Some(reported)) = triggers.reported(db, id)
  assert reported.name == "News"
  // What the delivery wrote stays when the sender ends the run after it.
  let assert Ok(Nil) = triggers.deliver(db, id, run.slot, triggers.Delivered)
  let assert Ok(Nil) =
    triggers.end(db, run, triggers.Sent("c1"), Some(triggers.Pending("")))
  let assert Ok([past]) = triggers.history(db, person, id)
  assert past.delivery == Some(triggers.Delivered)
  let assert Ok(seconds) = triggers.failing(db, id, run.slot, "not_sent")
  assert seconds == 0
  let assert Ok([past]) = triggers.history(db, person, id)
  assert past.delivery == Some(triggers.Pending("not_sent"))
  clear(db, person)
}
