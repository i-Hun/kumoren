//// The skills that an agent reads during a turn, through the router on
//// PostgreSQL.

import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None}
import gleam/string
import hub/access
import hub/company_people
import hub/context.{type Context}
import hub/support.{type Turn}
import people.{type Person}
import pog
import registry
import sessions
import skill_hub
import wisp

fn claimed(context: Context, question: String) -> Turn {
  let #(claim_key, body) = support.claim_until(context, question, 1000)
  support.Turn(
    id: support.text_of(body, "turn_id"),
    token: support.text_of(body, "token"),
    claim_key:,
  )
}

/// A turn of the person's own agent.
fn own_turn(context: Context, person: Person) -> Turn {
  let assert Ok(session) =
    context.conversations.open(person.id, "work", support.fresh("s"))
  let question = "Work " <> session
  let assert Ok(_) =
    context.accept_message(session, support.fresh("r"), question, person.id)
  claimed(context, question)
}

/// A turn of the agent of a team, asked by a member.
fn team_turn(context: Context, person: Person, team: String) -> Turn {
  let question = support.fresh("question")
  let response =
    access.open_team_conversation(
      context,
      person,
      team,
      support.fresh("plan"),
      fn(session) {
        let assert Ok(_) =
          context.accept_message(
            session,
            support.fresh("r"),
            question,
            sessions.per_turn_sandbox,
          )
        wisp.ok()
      },
    )
  assert response.status == 200
  claimed(context, question)
}

/// A skill in use whose text names its scope.
fn skill(db: pog.Connection, scope: String, name: String) -> Nil {
  described(db, scope, name, "Kept by " <> scope <> ".")
}

/// `description` is written into the front matter as it is.
fn described(
  db: pog.Connection,
  scope: String,
  name: String,
  description: String,
) -> Nil {
  published(db, scope, name, "SKILL.md", description)
}

fn published(
  db: pog.Connection,
  scope: String,
  name: String,
  path: String,
  description: String,
) -> Nil {
  let store = skill_hub.postgres(db)
  let text =
    "---\nname: "
    <> name
    <> "\ndescription: "
    <> description
    <> "\n---\nWords of "
    <> scope
    <> ".\n"
  let assert Ok(_) =
    skill_hub.save_draft(
      store,
      scopes: [scope],
      scope:,
      name:,
      version: 1,
      files: [skill_hub.File(path, text)],
      seen: None,
      person: "other",
    )
  let assert Ok(found) =
    skill_hub.inspect(store, scopes: [scope], scope:, name:, version: 1)
  list.each([registry.Submit, registry.Publish], fn(step) {
    let assert Ok(_) =
      skill_hub.change_state(
        store,
        scopes: [scope],
        scope:,
        name:,
        version: 1,
        sha256: found.sha256,
        step:,
        person: "other",
      )
  })
  let assert Ok(_) =
    registry.move_label(
      registry.postgres(db),
      scopes: [scope],
      record: registry.Record(scope, registry.Skill, name),
      label: "production",
      version: 1,
      seen: 0,
      person: "other",
    )
  Nil
}

fn ask(
  context: Context,
  turn: Turn,
  fields: List(#(String, String)),
) -> #(Int, String) {
  let body = list.map(fields, fn(field) { #(field.0, json.string(field.1)) })
  support.call(context, turn, turn.token, "skills", support.fresh("k"), body)
}

fn list_named(context: Context, turn: Turn, words: String) -> String {
  let assert #(200, body) =
    ask(context, turn, [#("action", "list"), #("words", words)])
  body
}

fn read(
  context: Context,
  turn: Turn,
  scope: String,
  name: String,
) -> #(Int, String) {
  ask(context, turn, [
    #("action", "read"),
    #("scope", scope),
    #("name", name),
  ])
}

/// The owner of a skill lets another scope use it.
fn share(db: pog.Connection, scope: String, name: String, with: String) -> Nil {
  let assert Ok(_) =
    skill_hub.change_access(
      skill_hub.postgres(db),
      scopes: [scope],
      scope:,
      name:,
      with:,
      grant: skill_hub.given,
      seen: 0,
      person: "other",
    )
  Nil
}

const unknown = #(404, "{\"error\":\"unknown_skill\"}")

pub fn an_agent_reads_only_what_its_person_may_use_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let person = company_people.someone(db, "Reader")
  let own = "personal/" <> person.id
  let theirs = "personal/" <> company_people.someone(db, "Other").id
  let team = "team/" <> support.fresh("t")
  let name = support.fresh("s")
  list.each([own, theirs, team], skill(db, _, name))
  let turn = own_turn(context, person)
  let found = list_named(context, turn, name)
  assert string.contains(found, own <> " " <> name)
  assert !string.contains(found, theirs)
  assert !string.contains(found, team)
  let assert #(200, text) = read(context, turn, own, name)
  assert string.contains(text, "Words of " <> own)
  assert read(context, turn, team, name) == unknown
  // A team lets the person use its skill.
  share(db, team, name, own)
  let assert #(200, shared) = read(context, turn, team, name)
  assert string.contains(shared, "Words of " <> team)
  // What another person wrote for themself stays out, shared or not.
  share(db, theirs, name, own)
  assert read(context, turn, theirs, name) == unknown
  assert !string.contains(list_named(context, turn, name), theirs)
}

pub fn the_agent_of_a_team_reads_nothing_of_the_person_test() -> Nil {
  use db <- support.with_database
  let context = support.with_sandboxes(support.hub(db, None))
  support.drain(context)
  use admin <- company_people.with_administrator(db)
  let person = company_people.someone(db, "Member")
  let team = company_people.team_of(db, admin, person.id)
  let asked = "team/" <> team
  let other = "team/" <> company_people.team_of(db, admin, person.id)
  let outside = "team/" <> support.fresh("t")
  let own = "personal/" <> person.id
  let name = support.fresh("s")
  list.each([own, asked, other, outside, "company"], skill(db, _, name))
  share(db, outside, name, own)
  // Not even what they share with the team themself.
  share(db, own, name, asked)
  let turn = team_turn(context, person, team)
  let found = list_named(context, turn, name)
  assert string.contains(found, asked <> " " <> name)
  assert string.contains(found, "company " <> name)
  assert !string.contains(found, own)
  assert !string.contains(found, other)
  assert !string.contains(found, outside)
  let assert #(200, _) = read(context, turn, asked, name)
  assert read(context, turn, own, name) == unknown
  assert read(context, turn, other, name) == unknown
  assert read(context, turn, outside, name) == unknown
}

pub fn an_agent_that_people_wrote_is_no_skill_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let person = company_people.someone(db, "Reader")
  let own = "personal/" <> person.id
  let name = support.fresh("a")
  published(db, own, name, "AGENT.md", "Answers.")
  let turn = own_turn(context, person)
  assert !string.contains(list_named(context, turn, name), own)
  assert read(context, turn, own, name) == unknown
}

pub fn one_list_is_bounded_and_keeps_each_skill_to_one_line_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let person = company_people.someone(db, "Reader")
  let own = "personal/" <> person.id
  let stem = support.fresh("s")
  let long = "\"First\\r\\nsecond\\nthird " <> string.repeat("x", 900) <> "\""
  list.index_map(list.repeat(Nil, 101), fn(_, number) {
    described(db, own, stem <> "-" <> int.to_string(number), long)
  })
  let turn = own_turn(context, person)
  let found = support.text_of(list_named(context, turn, stem), "content")
  let lines = string.split(found, "\n")
  assert list.length(lines) == 101
  assert !string.contains(found, "\r")
  assert list.all(lines, fn(line) { string.length(line) < 300 })
}

pub fn only_the_engine_that_holds_the_turn_reads_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let first = own_turn(context, company_people.someone(db, "Reader"))
  let second = own_turn(context, company_people.someone(db, "Reader"))
  let fields = [#("action", json.string("list"))]
  let with = fn(token) {
    support.call(context, first, token, "skills", "k", fields)
  }
  let assert #(401, _) = with("forged")
  let assert #(403, _) = with(second.token)
  let assert #(200, _) = with(first.token)
  let assert #(200, _) =
    support.call(context, first, first.token, "release", "release", [])
  let assert #(409, _) = with(first.token)
  Nil
}

pub fn a_request_without_an_action_is_refused_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let turn = own_turn(context, company_people.someone(db, "Reader"))
  assert ask(context, turn, [#("action", "write")])
    == #(422, "{\"error\":\"invalid_body\"}")
}

fn suggest(
  context: Context,
  turn: Turn,
  name: String,
  description: String,
  instructions: String,
) -> #(Int, String) {
  ask(context, turn, [
    #("action", "suggest"),
    #("name", name),
    #("description", description),
    #("instructions", instructions),
  ])
}

fn absent(db: pog.Connection, scope: String, name: String) -> Bool {
  skill_hub.inspect(
    skill_hub.postgres(db),
    scopes: [scope],
    scope:,
    name:,
    version: 1,
  )
  == Error(skill_hub.Refused(registry.NotFound))
}

pub fn a_suggestion_saves_nothing_test() -> Nil {
  use db <- support.with_database
  let context = support.with_sandboxes(support.hub(db, None))
  support.drain(context)
  use admin <- company_people.with_administrator(db)
  let person = company_people.someone(db, "Member")
  let team = company_people.team_of(db, admin, person.id)
  let name = support.fresh("s")
  let turn = team_turn(context, person, team)
  assert suggest(context, turn, name, "When: \"asked\"", "Do it.")
    == #(
      200,
      "{\"content\":\"Shown to your person. Nothing is saved unless they keep it.\"}",
    )
  assert absent(db, "personal/" <> person.id, name)
  assert absent(db, "team/" <> team, name)
}

pub fn a_suggestion_that_would_fail_the_check_is_refused_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let turn = own_turn(context, company_people.someone(db, "Reader"))
  let refused = fn(name, description, instructions, reason) {
    let #(status, body) =
      suggest(context, turn, name, description, instructions)
    assert status == 422
    assert string.contains(body, reason)
  }
  refused("Bad Name", "Reads.", "Do it.", "field_invalid name")
  refused("fine", "", "Do it.", "field_invalid description")
  refused("fine", string.repeat("x", 1025), "Do it.", "description")
  refused("fine\nlicense: x", "Reads.", "Do it.", "other_name")
  refused("fine", "Reads.", " ", "instructions")
  refused("fine", "Reads.", string.repeat("x", 20_001), "instructions")
}
