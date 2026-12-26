//// Who sees which page of the wiki, through the public API and the tools of a
//// turn (ADR-0112).

import exception
import gleam/dynamic/decode
import gleam/http.{type Method, Delete, Get, Post, Put}
import gleam/json.{type Json}
import gleam/list
import gleam/option.{None}
import gleam/string
import hub/api_session_support.{type Browser} as session
import hub/company_people
import hub/context.{type Context}
import hub/send_support
import hub/support.{type Turn}
import people
import pog
import wiki
import wiki_page as page
import wisp/simulate

type Signed {
  Signed(browser: Browser, id: String)
}

type Company {
  Company(
    context: Context,
    team: String,
    /// The administrator of the installation, who is also the lead of the team.
    lead: Signed,
    member: Signed,
  )
}

/// Every wiki is off again afterwards: other tests expect no wiki tools.
fn with_wiki(
  db: pog.Connection,
  scopes: List(String),
  run: fn() -> Nil,
) -> Nil {
  let set = fn(enabled) {
    list.each(["installation", ..scopes], fn(scope) {
      let assert Ok(Nil) = wiki.switch(db, scope, enabled)
    })
  }
  set(True)
  use <- exception.defer(fn() { set(False) })
  run()
}

fn company(run: fn(Company) -> Nil) -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let #(context, lead, lead_id) =
    session.company(support.hub(db, None), "Lena Lead")
  let #(_, member, member_id) = session.company(context, "Mike Member")
  let team = company_people.team_of(db, admin, member_id)
  company_people.lead(db, admin, team, lead_id)
  let scopes = [
    "personal/" <> lead_id,
    "personal/" <> member_id,
    "team/" <> team,
  ]
  use <- with_wiki(db, scopes)
  run(Company(context, team, Signed(lead, lead_id), Signed(member, member_id)))
}

fn ask(
  context: Context,
  who: Signed,
  method: Method,
  path: String,
  body: List(#(String, Json)),
) -> #(Int, String) {
  let request = session.ask(who.browser, method, "/api/v1/wiki/" <> path)
  let request = case method {
    Get -> request
    _ -> session.with_key(request, who.browser.form_key)
  }
  let request = case body {
    [] -> request
    _ -> simulate.json_body(request, json.object(body))
  }
  support.send(context, request)
}

fn statements(texts: List(#(String, String))) -> #(String, Json) {
  #(
    "statements",
    json.array(texts, fn(one) {
      json.object([
        #("text", json.string(one.0)),
        #("source", json.string(one.1)),
      ])
    }),
  )
}

fn page_of(title: String, text: String) -> List(#(String, Json)) {
  [
    #("kind", json.string("project")),
    #("title", json.string(title)),
    statements([#(text, "memory:1")]),
  ]
}

fn created(
  context: Context,
  who: Signed,
  body: List(#(String, Json)),
) -> String {
  let assert #(201, answer) = ask(context, who, Post, "pages", body)
  support.text_of(answer, "id")
}

/// Nothing of the page of the member reaches the lead: not the list, not the
/// search, not the address of the page, and no change of it.
pub fn a_page_of_a_colleague_is_not_there_test() -> Nil {
  use it <- company
  let word = support.fresh("secret")
  let id = created(it.context, it.member, page_of("Plan " <> word, word))
  let assert #(200, mine) =
    ask(it.context, it.member, Get, "pages?q=" <> word, [])
  assert string.contains(mine, id)
  let assert #(200, listed) = ask(it.context, it.lead, Get, "pages", [])
  assert !string.contains(listed, id)
  let assert #(200, found) =
    ask(it.context, it.lead, Get, "pages?q=" <> word, [])
  assert !string.contains(found, word)
  let assert #(200, of_team) =
    ask(it.context, it.lead, Get, "pages?team=" <> it.team, [])
  assert !string.contains(of_team, id)
  let path = "pages/" <> id
  let change = [
    #("seen", json.int(1)),
    #("title", json.string("taken")),
    statements([]),
  ]
  assert ask(it.context, it.lead, Get, path, []).0 == 404
  assert ask(it.context, it.lead, Put, path, change).0 == 404
  assert ask(it.context, it.lead, Delete, path, []).0 == 404
  assert ask(it.context, it.member, Get, path, []).0 == 200
}

pub fn a_member_writes_a_team_page_and_the_lead_deletes_it_test() -> Nil {
  use it <- company
  let body = [#("team", json.string(it.team)), ..page_of("Release", "Friday")]
  let id = created(it.context, it.member, body)
  let path = "pages/" <> id
  let assert #(200, read) = ask(it.context, it.lead, Get, path, [])
  assert string.contains(read, "Friday")
  assert string.contains(read, "memory:1")
  assert string.contains(read, "\"confirmed_at\"")
  assert ask(it.context, it.member, Delete, path, []).0 == 403
  assert ask(it.context, it.lead, Delete, path, []).0 == 204
  assert ask(it.context, it.member, Get, path, []).0 == 404
  // A page about a person is never of a team.
  let about = [
    #("team", json.string(it.team)),
    #("kind", json.string("person")),
    #("title", json.string("Mike")),
    statements([]),
  ]
  assert ask(it.context, it.member, Post, "pages", about).0 == 422
  assert ask(it.context, it.member, Get, "pages?team=nobody", []).0 == 404
}

pub fn what_a_person_wrote_stays_after_an_automatic_update_test() -> Nil {
  use it <- company
  let id = created(it.context, it.member, page_of("Stack", "Uses MySQL"))
  let change = [
    #("seen", json.int(1)),
    #("title", json.string("Stack")),
    statements([#("Uses PostgreSQL", "memory:1")]),
  ]
  let path = "pages/" <> id
  // An invisible character would slip another person's name past the check.
  let forged = [statements([#("x", "\u{200B}person:" <> it.lead.id)])]
  let forged = list.append(page_of("Forged", "x") |> list.take(2), forged)
  assert ask(it.context, it.member, Post, "pages", forged).0 == 422
  assert ask(it.context, it.member, Put, path, change).0 == 204
  assert ask(it.context, it.member, Put, path, change).0 == 409
  let subject =
    wiki.Subject(
      scope: "personal/" <> it.member.id,
      kind: page.Project,
      agent: "",
      title: "Stack",
    )
  let given = [#("Uses MySQL", "memory:1"), #("Runs on Linux", "memory:2")]
  let assert Ok(_) = wiki.record(it.context.db, subject, given)
  let assert #(200, read) = ask(it.context, it.member, Get, path, [])
  let current = {
    use text <- decode.field("text", decode.string)
    decode.success(text)
  }
  let version = {
    use texts <- decode.field("statements", decode.list(current))
    decode.success(texts)
  }
  let assert Ok([newest, ..]) =
    json.parse(read, decode.at(["history"], decode.list(version)))
  assert newest == ["Uses PostgreSQL", "Runs on Linux"]
}

pub fn only_unchanged_words_keep_another_person_as_the_source_test() -> Nil {
  use it <- company
  let member = "person:" <> it.member.id
  let lead = "person:" <> it.lead.id
  let id =
    created(it.context, it.member, [
      #("team", json.string(it.team)),
      #("kind", json.string("project")),
      #("title", json.string("Plan")),
      statements([#("Keep", lead), #("Change", "")]),
    ])
  let change = [
    #("seen", json.int(1)),
    #("title", json.string("Plan")),
    statements([
      #("Keep", member),
      #("Changed", member),
      #("Added", "  " <> member),
      #("Report", "memory:1"),
    ]),
  ]
  assert ask(it.context, it.lead, Put, "pages/" <> id, change).0 == 204
  let assert Ok(page.Page(history: [now, first], ..)) =
    wiki.read(
      it.context.db,
      id,
      scopes: ["team/" <> it.team],
      sections: page.EverySection,
    )
  assert list.map(first.statements, fn(one) { one.source }) == [member, member]
  assert list.map(now.statements, fn(one) { one.source })
    == [member, lead, lead, "memory:1"]
}

pub fn wiki_text_must_be_visible_and_fit_the_database_test() -> Nil {
  use it <- company
  let id = created(it.context, it.member, page_of("Plan", "One\nTwo"))
  let path = "pages/" <> id
  let cases = [
    #("A\u{200B}B", "One", "invalid_title"),
    #("Plan", "A\u{202E}B", "invalid_statements"),
    #(string.repeat("e\u{0301}", 200), "One", "invalid_title"),
  ]
  use #(title, text, code) <- list.each(cases)
  let create = page_of(title, text)
  let update = [
    #("seen", json.int(1)),
    #("title", json.string(title)),
    statements([#(text, "memory:1")]),
  ]
  use answer <- list.each([
    ask(it.context, it.member, Post, "pages", create),
    ask(it.context, it.member, Put, path, update),
  ])
  let assert #(422, body) = answer
  assert support.text_of(body, "error") == code
}

pub fn a_wiki_that_is_off_is_not_there_test() -> Nil {
  use it <- company
  let id = created(it.context, it.member, page_of("Old", "kept"))
  let off = fn(who, of) {
    ask(it.context, who, Put, "settings", [
      #("of", json.string(of)),
      #("enabled", json.bool(False)),
    ]).0
  }
  // Only an administrator switches the installation.
  assert off(it.member, "installation") == 403
  assert off(it.member, "personal") == 204
  assert ask(it.context, it.member, Get, "pages", []).0 == 404
  assert ask(it.context, it.member, Get, "pages/" <> id, []).0 == 404
  let assert #(200, settings) = ask(it.context, it.member, Get, "settings", [])
  assert string.contains(
    settings,
    "\"personal\":{\"enabled\":false,\"may_change\":true}",
  )
}

/// A conversation of the local user, whose tools the tests call.
fn started(context: Context) -> #(Turn, List(String)) {
  let #(claim_key, claim) =
    support.open_and_claim(context, support.fresh("wiki"))
  let assert Ok(tools) =
    json.parse(claim, decode.at(["tools"], decode.list(decode.string)))
  let turn =
    support.Turn(
      id: support.text_of(claim, "turn_id"),
      token: support.text_of(claim, "token"),
      claim_key:,
    )
  #(turn, tools)
}

fn used(
  context: Context,
  turn: Turn,
  call_id: String,
  tool: String,
  name: String,
  value: String,
) -> String {
  let arguments = json.object([#(name, json.string(value))]) |> json.to_string
  send_support.content(
    support.call(context, turn, turn.token, "send", "send", [
      #("call_id", json.string(call_id)),
      #("tool", json.string(tool)),
      #("arguments", json.string(arguments)),
    ]),
  )
}

fn written(context: Context, scope: String, title: String) -> String {
  let subject = wiki.Subject(scope:, kind: page.Project, agent: "", title:)
  let assert Ok(id) =
    wiki.record(context.db, subject, [#(title <> " is real", "memory:1")])
  id
}

pub fn the_agent_reads_with_the_rights_of_its_person_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let context = support.hub(db, None)
  support.drain(context)
  let local = people.local_user.id
  let team = company_people.team_of(db, admin, local)
  let colleague = company_people.someone(db, "Cora Colleague").id
  let scopes = [
    "personal/" <> local,
    "personal/" <> colleague,
    "team/" <> team,
  ]
  use <- with_wiki(db, scopes)
  let word = support.fresh("word")
  let own = written(context, "personal/" <> local, "own " <> word)
  let shared = written(context, "team/" <> team, "team " <> word)
  let other = written(context, "personal/" <> colleague, "other " <> word)
  let #(turn, tools) = started(context)
  assert list.contains(tools, "wiki_search")
  assert list.contains(tools, "wiki_read")
  let found = used(context, turn, "c1", "wiki_search", "query", word)
  assert string.contains(found, own)
  assert string.contains(found, shared)
  assert !string.contains(found, other)
  assert used(context, turn, "c2", "wiki_read", "id", other) == "no such page"
  assert string.contains(
    used(context, turn, "c3", "wiki_read", "id", own),
    "memory:1",
  )
  // Switched off during the turn, the pages are gone at once.
  let assert Ok(Nil) = wiki.switch(db, "installation", False)
  assert used(context, turn, "c4", "wiki_read", "id", own) == "no such page"
  let #(_, tools) = started(context)
  assert !list.contains(tools, "wiki_search")
  assert !list.contains(tools, "wiki_read")
}

pub fn the_agent_of_a_team_sees_no_personal_page_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let context = support.with_sandboxes(support.hub(db, None))
  support.drain(context)
  let local = people.local_user.id
  let team = company_people.team_of(db, admin, local)
  use <- with_wiki(db, ["personal/" <> local, "team/" <> team])
  let word = support.fresh("word")
  let own = written(context, "personal/" <> local, "own " <> word)
  let shared = written(context, "team/" <> team, "team " <> word)
  let question = support.fresh("question")
  let path = "/api/v1/teams/" <> team <> "/sessions/main/messages"
  let body = [#("text", json.string(question))]
  let assert #(202, _) =
    support.send(
      context,
      support.post(path, support.access_token, question, body),
    )
  let #(claim_key, claim) = support.claim_until(context, question, 1000)
  let turn =
    support.Turn(
      id: support.text_of(claim, "turn_id"),
      token: support.text_of(claim, "token"),
      claim_key:,
    )
  let found = used(context, turn, "c1", "wiki_search", "query", word)
  assert string.contains(found, shared)
  assert !string.contains(found, own)
  assert used(context, turn, "c2", "wiki_read", "id", own) == "no such page"
}
