//// An administrator decides through the API who enters the company.

import audit
import gleam/erlang/process
import gleam/http.{Get, Put}
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import hub/action_log_support as log
import hub/api_session_support.{type Browser, Browser}
import hub/company_people
import hub/context.{type Context, Context}
import hub/key_support
import hub/openapi.{type Value, Flag, Operation, Text}
import hub/support
import hub/webhook_support
import people
import pog
import rights
import storage
import webhooks
import wisp.{type Request}
import wisp/simulate

const forbidden = #(403, "{\"error\":\"forbidden\"}")

const unauthorized = #(401, "{\"error\":\"unauthorized\"}")

const last_administrator = #(409, "{\"error\":\"last_administrator\"}")

/// A company where nobody enters without an approval, and its only
/// administrator. Another test names the next one.
fn with_company(run: fn(Context, Browser, String) -> Nil) -> Nil {
  use db <- support.with_database
  let context =
    Context(
      ..support.hub(db, None),
      door: people.ApprovedOnly(first_administrator: None),
    )
  let #(context, admin, id) = api_session_support.company(context, "Admin")
  company_people.appointed(db, id, fn() { run(context, admin, id) })
}

fn remove(db: pog.Connection, id: String) -> Nil {
  let assert Ok(Nil) =
    rights.remove_person(rights.postgres(db), member: id, by: "installation")
  Nil
}

fn appoint(context: Context, id: String, by: String) -> Nil {
  let assert Ok(_) =
    rights.change_role(
      rights.postgres(context.db),
      scope: "company",
      member: id,
      role: Some(rights.Lead),
      seen: 0,
      person: by,
    )
  Nil
}

fn send(context: Context, request: Request) -> #(Int, String) {
  let answer = api_session_support.answer(context, request)
  #(answer.status, simulate.read_body(answer))
}

fn me(context: Context, browser: Browser) -> #(Int, String) {
  send(context, api_session_support.ask(browser, Get, "/api/v1/me"))
}

fn read(context: Context, browser: Browser) -> #(Int, String) {
  openapi.call(
    context,
    Operation(Get, "/api/v1/people"),
    api_session_support.ask(browser, Get, "/api/v1/people"),
  )
}

fn listed(context: Context, browser: Browser) -> List(Value) {
  let #(status, body) = read(context, browser)
  assert status == 200 as body
  let assert Some(people) =
    openapi.items(openapi.at(openapi.parse(body), ["people"]))
  people
}

fn decide(
  context: Context,
  browser: Browser,
  id: String,
  admitted: Bool,
) -> #(Int, String) {
  let request =
    api_session_support.ask(browser, Put, "/api/v1/people/" <> id <> "/access")
    |> simulate.json_body(json.object([#("admitted", json.bool(admitted))]))
    |> api_session_support.with_key(browser.form_key)
  openapi.call(context, Operation(Put, "/api/v1/people/{id}/access"), request)
}

/// The browser after a sign-in that went well.
fn enter(context: Context, subject: String) -> Browser {
  let entered = api_session_support.through_provider(context, subject, "Zoe")
  let assert Some(cookie) = api_session_support.session_of(entered)
  let #(status, body) = me(context, Browser(cookie, ""))
  assert status == 200
  Browser(cookie, support.text_of(body, "form_key"))
}

fn refused(context: Context, subject: String, code: String) -> Nil {
  let answer = api_session_support.through_provider(context, subject, "Zoe")
  api_session_support.sign_in_failed(answer, code)
}

fn is(person: Value, field: String, value: Value) -> Bool {
  openapi.at(person, [field]) == value
}

fn access(person: Value) -> Value {
  openapi.at(person, ["access"])
}

/// What the log says about this person besides their sign-ins.
fn decisions(context: Context, start: Int, id: String) -> List(log.Who) {
  log.who(log.targeting(log.after(context.db, start), "person/" <> id))
  |> list.filter(fn(entry) { string.starts_with(entry.0, "person.") })
}

pub fn an_administrator_decides_who_enters_test() -> Nil {
  use context, admin, by <- with_company
  let start = log.mark(context.db)
  let subject = api_session_support.fresh_subject()
  refused(context, subject, "waiting")
  let people = listed(context, admin)
  // Whoever waits comes before everybody else.
  let #(waiting, others) =
    list.split_while(people, fn(one) { access(one) == Text("waiting") })
  assert !list.any(others, fn(one) { access(one) == Text("waiting") })
  let assert Ok(zoe) = list.find(waiting, is(_, "subject", Text(subject)))
  assert is(zoe, "name", Text("Zoe"))
  assert is(zoe, "administrator", Flag(False))
  let assert Text(id) = openapi.at(zoe, ["id"])
  let assert Ok(own) = list.find(others, is(_, "id", Text(by)))
  assert access(own) == Text("admitted")
  assert is(own, "administrator", Flag(True))

  let #(status, body) = decide(context, admin, id, True)
  assert status == 200
  assert access(openapi.parse(body)) == Text("admitted")
  let browser = enter(context, subject)
  assert string.contains(me(context, browser).1, "\"administrator\":false")
  assert string.contains(me(context, admin).1, "\"administrator\":true")
  // A role of theirs, to see it go.
  appoint(context, id, by)
  assert string.contains(me(context, browser).1, "\"administrator\":true")

  let #(status, body) = decide(context, admin, id, False)
  assert status == 200
  assert access(openapi.parse(body)) == Text("shut_out")
  assert is(openapi.parse(body), "administrator", Flag(False))
  assert me(context, browser) == unauthorized
  refused(context, subject, "disabled")

  assert decide(context, admin, id, True).0 == 200
  let again = enter(context, subject)
  assert string.contains(me(context, again).1, "\"administrator\":false")
  let done = fn(name) { #(name, audit.Person(by), None, audit.Done) }
  assert decisions(context, start, id)
    == [done("person.enabled"), done("person.disabled"), done("person.enabled")]
}

pub fn a_repeated_decision_is_no_second_one_test() -> Nil {
  use context, admin, by <- with_company
  let subject = api_session_support.fresh_subject()
  refused(context, subject, "waiting")
  let assert Ok(zoe) =
    list.find(listed(context, admin), is(_, "subject", Text(subject)))
  let assert Text(id) = openapi.at(zoe, ["id"])
  let start = log.mark(context.db)
  let first = decide(context, admin, id, True)
  let browser = enter(context, subject)
  assert decide(context, admin, id, True) == first
  // The session of a person who is in already goes on.
  assert me(context, browser).0 == 200
  let first = decide(context, admin, id, False)
  assert decide(context, admin, id, False) == first
  assert first.0 == 200
  assert decisions(context, start, id)
    == [
      #("person.enabled", audit.Person(by), None, audit.Done),
      #("person.disabled", audit.Person(by), None, audit.Done),
    ]
}

pub fn nobody_but_an_administrator_sees_or_decides_test() -> Nil {
  use context, admin, admin_id <- with_company
  let #(_, bob, bob_id) = api_session_support.company(context, "Bob")
  let before = listed(context, admin)
  let start = log.mark(context.db)
  assert read(context, bob) == forbidden
  assert decide(context, bob, admin_id, False) == forbidden
  assert decide(context, bob, bob_id, True) == forbidden
  // Whether a person exists is not for them either.
  assert decide(context, bob, "nobody", True) == forbidden
  let entries = log.after(context.db, start)
  let denied = fn(name) { #(name, audit.Person(bob_id), None, audit.Denied) }
  assert log.who(log.targeting(entries, "people")) == [denied("people.read")]
  assert log.who(log.targeting(entries, "person"))
    == [
      denied("person.disabled"),
      denied("person.enabled"),
      denied("person.enabled"),
    ]
  assert list.length(entries) == 4
  assert listed(context, admin) == before
  assert me(context, admin).0 == 200
}

pub fn the_last_administrator_stays_test() -> Nil {
  use context, admin, id <- with_company
  let start = log.mark(context.db)
  assert decide(context, admin, id, False) == last_administrator
  assert string.contains(me(context, admin).1, "\"administrator\":true")
  assert decisions(context, start, id) == []
  assert log.who(log.targeting(log.after(context.db, start), "person"))
    == [#("person.disabled", audit.Person(id), None, audit.Denied)]
  let #(_, bob, bob_id) = api_session_support.company(context, "Bob")
  appoint(context, bob_id, id)
  assert decide(context, admin, id, False).0 == 200
  assert me(context, admin) == unauthorized
  assert decide(context, bob, bob_id, False) == last_administrator
  remove(context.db, bob_id)
}

/// The role goes while the decision waits for the same person.
pub fn who_is_no_administrator_any_more_lets_nobody_in_test() -> Nil {
  use context, _, id <- with_company
  let #(_, bob, bob_id) = api_session_support.company(context, "Bob")
  appoint(context, bob_id, id)
  let #(_, _, zoe_id) = api_session_support.company(context, "Zoe")
  let assert Ok(Nil) =
    people.disable(context.people, person_id: zoe_id, by: audit.Installation)
  let held = process.new_subject()
  process.spawn(fn() {
    use other <- support.with_database
    let assert Error(_) =
      pog.transaction(other, fn(tx) {
        let assert Ok(Nil) =
          people.enable(
            people.in_transaction(tx),
            person_id: zoe_id,
            by: audit.Installation,
          )
        process.send(held, Nil)
        process.sleep(700)
        // Zoe stays shut out, and Bob has lost his role by now.
        Error(Nil)
      })
    Nil
  })
  let assert Ok(Nil) = process.receive(held, within: 5000)
  process.spawn(fn() {
    use other <- support.with_database
    process.sleep(300)
    remove(other, bob_id)
  })
  assert decide(context, bob, zoe_id, True) == forbidden
  let assert Ok(everybody) = people.everybody(context.people)
  let assert Ok(zoe) =
    list.find(everybody, fn(listed) { listed.person.id == zoe_id })
  assert zoe.status == people.Disabled
}

pub fn a_read_is_recorded_or_not_answered_test() -> Nil {
  use context, admin, id <- with_company
  let start = log.mark(context.db)
  assert read(context, admin).0 == 200
  assert log.who(log.targeting(log.after(context.db, start), "people"))
    == [#("people.read", audit.Person(id), None, audit.Allowed)]
  let deaf = Context(..context, record: fn(_) { Error(storage.Unavailable) })
  assert read(deaf, admin) == #(503, "{\"error\":\"try_again\"}")
}

pub fn the_local_user_is_on_the_list_only_without_a_company_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let local = people.local_user.id
  let browser = api_session_support.sign_in(context)
  let assert Ok(_) =
    rights.first_administrator(rights.postgres(db), person: local)
  let has_local = fn(people) { list.any(people, is(_, "id", Text(local))) }
  assert has_local(listed(context, browser))
  assert decide(context, browser, local, False)
    == #(409, "{\"error\":\"local_user\"}")
  let #(context, admin, id) = api_session_support.company(context, "Admin")
  appoint(context, id, local)
  assert !has_local(listed(context, admin))
  remove(db, local)
  remove(db, id)
}

/// They got no cookie, and nothing else opens the API.
pub fn a_person_who_waits_has_no_way_in_test() -> Nil {
  use context, _, _ <- with_company
  let answer =
    api_session_support.through_provider(
      context,
      api_session_support.fresh_subject(),
      "Zoe",
    )
  api_session_support.sign_in_failed(answer, "waiting")
  let browser = Browser(log.cookie(answer), "")
  assert me(context, browser) == unauthorized
  assert send(
      context,
      api_session_support.message(browser, support.fresh("s"), "Hello"),
    )
    == unauthorized
}

/// Like the command `disable`: the keys of the person end for good (ADR-0065).
pub fn whoever_is_shut_out_starts_nothing_with_a_key_of_theirs_test() -> Nil {
  use context, admin, _ <- with_company
  let #(_, _, zoe) = api_session_support.company(context, "Zoe")
  let key = key_support.key(context, zoe)
  let own = webhooks.person_owner(zoe)
  list.each([key.id, own], fn(owner) {
    let assert Ok(_) =
      webhooks.turn_on(
        context.db,
        webhook_support.settings("hooks.example.com"),
        owner:,
        url: webhook_support.url,
      )
  })
  assert key_support.say(context, key, "orders", "r-1").0 == 202
  let ended = key_support.problem("key_revoked", 401)
  assert decide(context, admin, zoe, False).0 == 200
  assert webhooks.address(context.db, owner: key.id) == Ok(None)
  assert webhooks.address(context.db, owner: own) == Ok(None)
  assert key_support.say(context, key, "later", "r-2") == ended
  assert result.is_error(context.conversations.find(
    zoe,
    key_support.full(key, "later"),
  ))
  assert decide(context, admin, zoe, True).0 == 200
  assert key_support.say(context, key, "later", "r-3") == ended
}
