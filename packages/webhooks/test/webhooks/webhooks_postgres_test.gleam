//// The module through its public file on a real PostgreSQL, with the real queue
//// and a program that is a function. `DATABASE_URL` must point at a disposable
//// database with every migration applied.

import envoy
import gleam/erlang/atom
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/otp/static_supervisor as supervisor
import gleam/string
import jobs
import pog
import storage
import webhook_erasure
import webhooks.{type Request, type Settings, Settings}
import webhooks/sql

const url = "https://hooks.example.com/in"

fn with_db(run: fn(pog.Connection) -> Nil) -> Nil {
  let assert Ok(address) = envoy.get("DATABASE_URL")
  let assert Ok(config) =
    storage.pool(process.new_name("test_pool"), address, 4)
  let assert Ok(started) = pog.start(config)
  run(started.data)
  process.send_exit(started.pid)
}

fn settings() -> Settings {
  let assert Ok(hosts) = webhooks.read_hosts("hooks.example.com")
  Settings(hosts:, secret: "a secret of the hub")
}

/// A key with an address.
fn key(db: pog.Connection) -> String {
  let key_id = "k" <> int.to_string(int.random(1_000_000_000))
  let assert Ok("whsec_" <> _) =
    webhooks.turn_on(db, settings(), owner: key_id, url:)
  key_id
}

fn add(db: pog.Connection, key_id: String, state: webhooks.State) -> Nil {
  assert webhooks.add(
      db,
      owner: key_id,
      turn_id: "t1",
      conversation: "orders",
      team: None,
      state:,
    )
    == Ok(Nil)
}

/// One try, and the messages that the program got in it.
fn attempt(
  db: pog.Connection,
  settings: Settings,
  key_id: String,
  number: Int,
  answer: Result(Nil, webhooks.SendError),
) -> #(jobs.Outcome, List(Request)) {
  let got = process.new_subject()
  let id = key_id <> "-" <> int.to_string(number)
  let outcome =
    webhooks.deliver(
      db,
      settings,
      fn(request) {
        process.send(got, request)
        answer
      },
      id,
    )
  let requests = case process.receive(got, within: 0) {
    Ok(request) -> [request]
    Error(Nil) -> []
  }
  #(outcome, requests)
}

fn deliveries(db: pog.Connection, key_id: String) -> List(webhooks.Delivery) {
  let assert Ok(listed) = webhooks.after(db, owner: key_id, number: 0)
  list.map(listed, fn(one) { one.delivery })
}

pub fn a_program_hears_of_a_turn_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  add(db, key_id, webhooks.Done)
  assert deliveries(db, key_id) == [webhooks.Pending]
  let assert #(outcome, [request]) = attempt(db, settings(), key_id, 1, Ok(Nil))
  assert outcome == jobs.done
  assert request.url == url
  let assert Ok(id) = list.key_find(request.headers, "webhook-id")
  assert id == key_id <> "-1"
  let assert Ok([listed]) = webhooks.after(db, owner: key_id, number: 0)
  assert request.body
    == "{\"type\":\"turn.done\",\"timestamp\":\""
    <> listed.created_at
    <> "\",\"data\":{\"key_id\":\""
    <> key_id
    <> "\",\"number\":1,\"conversation\":\"orders\",\"turn_id\":\"t1\"}}"
  assert listed
    == webhooks.Listed(
      number: 1,
      event: "turn.done",
      about: webhooks.OfTurn(turn_id: "t1", conversation: "orders", team: None),
      created_at: listed.created_at,
      delivery: webhooks.Delivered,
    )
  // Another copy of the hub took the job too.
  assert attempt(db, settings(), key_id, 1, Ok(Nil)) == #(jobs.done, [])
}

pub fn a_notice_about_a_card_names_the_card_and_its_attempt_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  let card = fn(key_id, state) {
    webhooks.add_card(
      db,
      key_id:,
      team: "sales",
      task_id: "task-9",
      revision: 2,
      state:,
    )
  }
  assert card(key_id, webhooks.CardInReview) == Ok(Nil)
  let #(outcome, requests) = attempt(db, settings(), key_id, 1, Ok(Nil))
  assert outcome == jobs.done
  let assert [request] = requests
  let assert Ok([listed]) = webhooks.after(db, owner: key_id, number: 0)
  assert request.body
    == "{\"type\":\"task.review\",\"timestamp\":\""
    <> listed.created_at
    <> "\",\"data\":{\"key_id\":\""
    <> key_id
    <> "\",\"number\":1,\"team\":\"sales\",\"task_id\":\"task-9\",\"revision\":2}}"
  assert listed
    == webhooks.Listed(
      number: 1,
      event: "task.review",
      about: webhooks.OfCard(team: "sales", task_id: "task-9", revision: 2),
      created_at: listed.created_at,
      delivery: webhooks.Delivered,
    )
  // Turns and cards share the numbers of a key.
  add(db, key_id, webhooks.Done)
  assert card(key_id, webhooks.CardBlocked) == Ok(Nil)
  assert card("never-seen", webhooks.CardDone) == Ok(Nil)
  let assert Ok(rest) = webhooks.after(db, owner: key_id, number: 1)
  assert list.map(rest, fn(one) { #(one.number, one.event) })
    == [#(2, "turn.done"), #(3, "task.blocked")]
}

pub fn a_key_without_an_address_hears_nothing_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  assert webhooks.turn_off(db, owner: key_id) == Ok(Nil)
  assert webhooks.turn_off(db, owner: key_id) == Ok(Nil)
  assert webhooks.address(db, owner: key_id) == Ok(None)
  add(db, key_id, webhooks.Done)
  add(db, "never-seen", webhooks.Done)
  assert webhooks.after(db, owner: key_id, number: 0) == Ok([])
}

pub fn an_address_that_fails_gets_a_pause_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  add(db, key_id, webhooks.Done)
  add(db, key_id, webhooks.WaitsForPerson)
  let assert #(outcome, [_]) =
    attempt(db, settings(), key_id, 1, Error(webhooks.other_status(500)))
  assert outcome == jobs.retry("HTTP 500")
  let assert Ok(Some(address)) = webhooks.address(db, owner: key_id)
  assert option.is_some(address.failing_since)
  // The other notice of this address waits as well, so nobody waits for it.
  let held = jobs.retry("the address is off or has just failed")
  assert attempt(db, settings(), key_id, 2, Ok(Nil)) == #(held, [])
  let assert Ok(_) = sql.end_pause(db, key_id)
  let assert #(_, [_]) = attempt(db, settings(), key_id, 2, Ok(Nil))
  assert webhooks.address(db, owner: key_id)
    == Ok(Some(webhooks.Address(url, None)))
  assert deliveries(db, key_id) == [webhooks.Pending, webhooks.Delivered]
}

pub fn a_notice_is_tried_for_a_day_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  add(db, key_id, webhooks.Failed)
  let age = fn(seconds) {
    let assert Ok(returned) = sql.age_notice(db, key_id, 1, seconds)
    assert returned.count == 1
    Nil
  }
  age(86_300.0)
  assert deliveries(db, key_id) == [webhooks.Pending]
  let assert #(_, [_]) =
    attempt(db, settings(), key_id, 1, Error(webhooks.other_status(500)))
  let assert Ok(_) = sql.end_pause(db, key_id)
  age(101.0)
  assert attempt(db, settings(), key_id, 1, Ok(Nil))
    == #(jobs.give_up("a day has passed"), [])
  assert deliveries(db, key_id) == [webhooks.Missed]
}

pub fn old_notices_are_forgotten_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  add(db, key_id, webhooks.Done)
  add(db, key_id, webhooks.Done)
  let assert Ok(_) = sql.age_notice(db, key_id, 1, 200_000.0)
  let assert Ok(dropped) = webhooks.drop_old(db, older_than_seconds: 190_000)
  assert dropped >= 1
  let assert Ok([kept]) = webhooks.after(db, owner: key_id, number: 0)
  assert kept.number == 2
}

/// Whoever sets another address gets what the old one did not take.
pub fn a_new_address_gets_the_notices_of_the_day_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  add(db, key_id, webhooks.Stopped)
  assert webhooks.turn_off(db, owner: key_id) == Ok(Nil)
  let held = jobs.retry("the address is off or has just failed")
  assert attempt(db, settings(), key_id, 1, Ok(Nil)) == #(held, [])
  let other = url <> "/2"
  let assert Ok(_) = webhooks.turn_on(db, settings(), owner: key_id, url: other)
  let assert #(_, [request]) = attempt(db, settings(), key_id, 1, Ok(Nil))
  assert request.url == other
}

/// The old address was still being called when the new one was set.
pub fn a_new_address_does_not_pay_for_the_old_one_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  add(db, key_id, webhooks.Done)
  let outcome =
    webhooks.deliver(
      db,
      settings(),
      fn(_) {
        let assert Ok(_) =
          webhooks.turn_on(db, settings(), owner: key_id, url: url <> "/2")
        Error(webhooks.other_status(500))
      },
      key_id <> "-1",
    )
  assert outcome == jobs.retry("HTTP 500")
  assert webhooks.address(db, owner: key_id)
    == Ok(Some(webhooks.Address(url <> "/2", None)))
}

pub fn a_host_that_is_not_listed_gets_nothing_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  assert webhooks.turn_on(
      db,
      settings(),
      owner: key_id,
      url: "https://evil.test/",
    )
    == Error(webhooks.HostNotListed)
  assert webhooks.turn_on(db, settings(), owner: key_id, url: "evil")
    == Error(webhooks.InvalidUrl)
  // The first address still stands. Then the operator takes its host away.
  add(db, key_id, webhooks.Done)
  let nowhere = Settings(..settings(), hosts: [])
  assert attempt(db, nowhere, key_id, 1, Ok(Nil))
    == #(jobs.retry("the host is not listed any more"), [])
}

/// Turns of one key that end at the same moment. A program that read up to a
/// number misses nothing below it.
pub fn notices_at_once_get_numbers_without_a_gap_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  let done = process.new_subject()
  list.each(list.repeat(Nil, 20), fn(_) {
    process.spawn(fn() {
      let added = {
        use tx <- storage.transaction(db, on_failure: fn(failure) { failure })
        webhooks.add(
          tx,
          owner: key_id,
          turn_id: "t1",
          conversation: "orders",
          team: None,
          state: webhooks.Done,
        )
      }
      process.send(done, added)
    })
  })
  list.each(list.repeat(Nil, 20), fn(_) {
    assert process.receive(done, within: 5000) == Ok(Ok(Nil))
  })
  let assert Ok(listed) = webhooks.after(db, owner: key_id, number: 0)
  assert list.map(listed, fn(one) { one.number })
    == int.range(from: 20, to: 0, with: [], run: list.prepend)
  let assert Ok(rest) = webhooks.after(db, owner: key_id, number: 18)
  assert list.map(rest, fn(one) { one.number }) == [19, 20]
}

pub fn a_notice_goes_with_the_change_that_it_tells_about_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  let rolled_back = {
    use tx <- storage.transaction(db, on_failure: fn(_) { "failure" })
    add(tx, key_id, webhooks.Done)
    Error("the change was refused")
  }
  assert rolled_back == Error("the change was refused")
  assert webhooks.after(db, owner: key_id, number: 0) == Ok([])
}

/// The queue brings the notice again after the program was down.
pub fn the_queue_brings_every_notice_test() -> Nil {
  use db <- with_db
  let key_id = key(db)
  add(db, key_id, webhooks.Done)
  let calls = process.new_subject()
  // Jobs of other tests come here too.
  let send = fn(request: Request) {
    case string.contains(request.body, key_id) {
      False -> Ok(Nil)
      True -> {
        process.send(calls, request)
        refuse_once(db, key_id)
      }
    }
  }
  let assert Ok(address) = envoy.get("DATABASE_URL")
  let workers = [webhooks.worker(db, settings(), send)]
  let assert Ok(started) =
    supervisor.new(supervisor.OneForOne)
    |> supervisor.add(jobs.supervised_as("webhooks_test", address, workers))
    |> supervisor.start
  let assert Ok(first) = process.receive(calls, within: 20_000)
  let assert Ok(second) = process.receive(calls, within: 30_000)
  assert list.key_find(first.headers, "webhook-id")
    == list.key_find(second.headers, "webhook-id")
  assert delivered(db, key_id, 100)
  stop(started.pid)
}

/// The pool must not close under a job.
fn stop(supervisor: process.Pid) -> Nil {
  let monitor = process.monitor(supervisor)
  process.unlink(supervisor)
  process.send_abnormal_exit(supervisor, atom.create("shutdown"))
  let assert Ok(Nil) =
    process.new_selector()
    |> process.select_specific_monitor(monitor, fn(_) { Nil })
    |> process.selector_receive(within: 20_000)
  Nil
}

/// The first message to an address that has never failed.
fn refuse_once(
  db: pog.Connection,
  key_id: String,
) -> Result(Nil, webhooks.SendError) {
  let assert Ok(Some(address)) = webhooks.address(db, owner: key_id)
  case address.failing_since {
    None -> Error(webhooks.other_status(503))
    Some(_) -> Ok(Nil)
  }
}

fn delivered(db: pog.Connection, key_id: String, left: Int) -> Bool {
  case deliveries(db, key_id) {
    [webhooks.Delivered] -> True
    _ if left > 0 -> {
      process.sleep(100)
      delivered(db, key_id, left - 1)
    }
    _ -> False
  }
}

/// A person hears of their own conversations at their own address.
pub fn a_person_hears_of_a_conversation_and_no_key_is_named_test() -> Nil {
  use db <- with_db
  let person = key(db) <> "p"
  let owner = webhooks.person_owner(person)
  let url = "https://hooks.example.com/me"
  let assert Ok("whsec_" <> _) = webhooks.turn_on(db, settings(), owner:, url:)
  let assert Ok(Nil) =
    webhooks.add(
      db,
      owner:,
      turn_id: "turn-" <> person,
      conversation: "standup",
      team: Some("sales"),
      state: webhooks.Done,
    )
  let assert Ok([listed]) = webhooks.after(db, owner:, number: 0)
  assert listed.about
    == webhooks.OfTurn("turn-" <> person, "standup", Some("sales"))
  let sent = process.new_subject()
  let outcome =
    webhooks.deliver(
      db,
      settings(),
      fn(request) {
        process.send(sent, request)
        Ok(Nil)
      },
      owner <> "-1",
    )
  assert outcome == jobs.done
  let assert Ok(request) = process.receive(sent, within: 0)
  assert request.body
    == "{\"type\":\"turn.done\",\"timestamp\":\""
    <> listed.created_at
    <> "\",\"data\":{\"number\":1,\"conversation\":\"standup\",\"turn_id\":\"turn-"
    <> person
    <> "\",\"team\":\"sales\"}}"
  // An erased conversation takes its notices, an erased person the address.
  let assert Ok(Nil) = webhook_erasure.turns(db, ["turn-" <> person])
  assert webhooks.after(db, owner:, number: 0) == Ok([])
  let assert Ok(Nil) = webhook_erasure.of_person(db, person)
  assert webhooks.address(db, owner:) == Ok(None)
}
