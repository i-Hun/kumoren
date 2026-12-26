import envoy
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import pog
import storage
import wiki
import wiki/db/sql
import wiki_erasure as erasure
import wiki_page.{EverySection, Page, SectionOf} as page

fn database(run: fn(pog.Connection, String) -> Nil) -> Nil {
  with_pool(1, run)
}

fn with_pool(size: Int, run: fn(pog.Connection, String) -> Nil) -> Nil {
  let assert Ok(url) = envoy.get("DATABASE_URL")
  let assert Ok(pool) = storage.pool(process.new_name("wiki_test"), url, size)
  let assert Ok(started) = pog.start(pool)
  let person = "p-" <> int.to_string(int.random(1_000_000_000))
  run(started.data, person)
  process.send_exit(started.pid)
}

fn project(person: String, agent: String, title: String) -> wiki.Subject {
  wiki.Subject(scope: "personal/" <> person, kind: page.Project, agent:, title:)
}

fn titles(
  db: pog.Connection,
  person: String,
  sections: page.Sections,
  query: String,
) -> List(String) {
  let assert Ok(found) =
    wiki.pages(
      db,
      scopes: ["personal/" <> person],
      sections:,
      query:,
      limit: 10,
    )
  list.map(found, fn(head) { head.title })
}

pub fn the_section_of_an_agent_is_for_that_agent_and_its_person_test() -> Nil {
  use db, person <- database
  let assert Ok(_) =
    wiki.record(db, project(person, "", "All"), [#("one", "memory:1")])
  let assert Ok(id) =
    wiki.record(db, project(person, "team/a", "Note"), [#("two", "memory:2")])
  assert titles(db, person, EverySection, "") == ["All", "Note"]
  assert titles(db, person, SectionOf("team/a"), "") == ["All", "Note"]
  assert titles(db, person, SectionOf("team/b"), "") == ["All"]
  assert titles(db, person, SectionOf(""), "two") == []
  let scopes = ["personal/" <> person]
  assert wiki.read(db, id, scopes:, sections: SectionOf("team/b"))
    == Error(wiki.NotFound)
}

pub fn a_search_wants_every_word_test() -> Nil {
  use db, person <- database
  let assert Ok(_) =
    wiki.record(db, project(person, "", "Release"), [
      #("Ships on Friday", "memory:1"),
    ])
  assert titles(db, person, EverySection, "release friday") == ["Release"]
  assert titles(db, person, EverySection, "release monday") == []
  assert titles(db, person, EverySection, "100%") == []
}

// The agent and title are separated by a newline in the page id's input.
// Hold the same id for a different subject, so both writers can pass a check
// of the subject alone before either gets to insert the page.
fn first_claims(
  db: pog.Connection,
  person: String,
  write: fn(wiki.Subject, String) -> a,
) -> #(a, a) {
  let inbox = process.new_subject()
  let subject = project(person, "blue\nsky", "Mine")
  let assert Error(pog.TransactionRolledBack(Nil)) =
    pog.transaction(db, fn(tx) {
      let holder = project(person, "blue", "sky\nmine")
      let assert Ok(_) = wiki.create(tx, holder, [], person:)
      list.each(["one", "two"], fn(text) {
        process.spawn(fn() { process.send(inbox, write(subject, text)) })
        Nil
      })
      wait_for_both(tx, 200)
      Error(Nil)
    })
  let assert Ok(first) = process.receive(inbox, within: 5000)
  let assert Ok(second) = process.receive(inbox, within: 5000)
  #(first, second)
}

fn wait_for_both(tx: pog.Connection, tries: Int) -> Nil {
  let assert Ok(found) = sql.waiting(tx)
  case found.rows, tries {
    [_, _, ..], _ -> Nil
    _, 0 -> panic as "both writers must be waiting for the page id"
    _, _ -> {
      process.sleep(10)
      wait_for_both(tx, tries - 1)
    }
  }
}

pub fn concurrent_creators_get_one_page_and_one_exists_test() -> Nil {
  use db, person <- with_pool(3)
  let #(first, second) =
    first_claims(db, person, fn(subject, text) {
      wiki.create(db, subject, [#(text, "memory:1")], person:)
    })
  let assert Ok(id) = result.or(first, second)
  assert list.contains([first, second], Error(wiki.Exists(id)))
}

pub fn concurrent_first_records_write_two_versions_of_one_page_test() -> Nil {
  use db, person <- with_pool(3)
  let #(first, second) =
    first_claims(db, person, fn(subject, text) {
      wiki.record(db, subject, [#(text, "memory:1")])
    })
  let assert Ok(id) = first
  assert second == Ok(id)
  let scopes = ["personal/" <> person]
  let assert Ok(Page(history: [latest, original], ..)) =
    wiki.read(db, id, scopes:, sections: EverySection)
  assert latest.number == 2
  assert latest.statements != original.statements
}

pub fn an_id_collision_does_not_give_one_subject_anothers_page_test() -> Nil {
  use db, person <- database
  let subject = project(person, "blue", "sky\nmine")
  let other = project(person, "blue\nsky", "Mine")
  let assert Ok(_) = wiki.record(db, subject, [#("private", "memory:1")])
  assert wiki.create(db, other, [], person:) == Error(wiki.NotFound)
  assert wiki.record(db, other, []) == Error(wiki.NotFound)
}

pub fn the_title_limit_counts_code_points_test() -> Nil {
  use db, person <- database
  let title = string.repeat("e\u{0301}", 100)
  let assert Ok(id) = wiki.create(db, project(person, "", title), [], person:)
  let long = title <> "x"
  assert wiki.create(db, project(person, "", long), [], person:)
    == Error(wiki.Invalid("title"))
  assert wiki.save(
      db,
      id,
      scopes: ["personal/" <> person],
      seen: 1,
      title: long,
      statements: [],
      person:,
    )
    == Error(wiki.Invalid("title"))
}

pub fn the_agent_limit_counts_code_points_test() -> Nil {
  use db, person <- database
  let agent = string.repeat("e\u{0301}", 100)
  let assert Ok(_) = wiki.record(db, project(person, agent, "Note"), [])
  assert wiki.record(db, project(person, agent <> "x", "Note"), [])
    == Error(wiki.Invalid("agent"))
}

pub fn the_statement_limit_counts_code_points_test() -> Nil {
  use db, person <- database
  let subject = project(person, "", "Note")
  let text = string.repeat("e\u{0301}", 1000)
  let assert Ok(_) = wiki.record(db, subject, [#(text, "memory:1")])
  assert wiki.record(db, subject, [#(text <> "x", "memory:1")])
    == Error(wiki.Invalid("statements"))
}

pub fn the_source_limit_counts_code_points_test() -> Nil {
  use db, person <- database
  let subject = project(person, "", "Note")
  let source = string.repeat("e\u{0301}", 250)
  let assert Ok(_) = wiki.record(db, subject, [#("text", source)])
  assert wiki.record(db, subject, [#("text", source <> "x")])
    == Error(wiki.Invalid("statements"))
}

pub fn a_deleted_page_is_not_made_again_test() -> Nil {
  use db, person <- database
  let subject = project(person, "", "Gone")
  let assert Ok(id) = wiki.record(db, subject, [#("one", "memory:1")])
  let scopes = ["personal/" <> person]
  let assert Ok(Nil) = wiki.delete(db, id, scopes:)
  assert wiki.record(db, subject, [#("one", "memory:1")]) == Error(wiki.Deleted)
  assert titles(db, person, EverySection, "") == []
  // The person may still make it themself.
  let assert Ok(_) = wiki.create(db, subject, [], person:)
  assert titles(db, person, EverySection, "") == ["Gone"]
}

pub fn a_removed_statement_does_not_come_back_test() -> Nil {
  use db, person <- database
  let subject = project(person, "", "Stack")
  let given = [#("wrong", "memory:1"), #("right", "memory:2")]
  let assert Ok(id) = wiki.record(db, subject, given)
  let scopes = ["personal/" <> person]
  let assert Ok(Nil) =
    wiki.save(
      db,
      id,
      scopes:,
      seen: 1,
      title: "Stack",
      statements: [#("right", "memory:2")],
      person:,
    )
  let assert Ok(_) = wiki.record(db, subject, given)
  let assert Ok(Page(history: [current, ..], ..)) =
    wiki.read(db, id, scopes:, sections: EverySection)
  assert list.map(current.statements, fn(one) { one.text }) == ["right"]
}

pub fn a_recreated_page_still_refuses_a_withdrawn_source_test() -> Nil {
  use db, person <- database
  let subject = project(person, "", "Rebuilt")
  let scopes = [subject.scope]
  let assert Ok(id) = wiki.record(db, subject, [#("wrong", "memory:1")])
  let assert Ok(Nil) =
    wiki.save(
      db,
      id,
      scopes:,
      seen: 1,
      title: subject.title,
      statements: [],
      person:,
    )
  let assert Ok(Nil) = wiki.delete(db, id, scopes:)
  assert wiki.create(db, subject, [], person:) == Ok(id)
  let given = [#("reworded", "memory:1"), #("new", "memory:2")]
  assert wiki.record(db, subject, given) == Ok(id)
  let assert Ok(Page(history: [current, recreated], ..)) =
    wiki.read(db, id, scopes:, sections: EverySection)
  assert recreated.statements == []
  assert list.map(current.statements, fn(one) { one.text }) == ["new"]
}

pub fn an_erased_person_leaves_no_page_and_no_name_test() -> Nil {
  use db, person <- database
  let assert Ok(_) =
    wiki.record(db, project(person, "", "Mine"), [#("one", "memory:1")])
  let team = "team/" <> person
  let subject =
    wiki.Subject(scope: team, kind: page.Project, agent: "", title: "Ours")
  let statements = [
    #("their words", "person:" <> person),
    #("kept", "memory:2"),
  ]
  let assert Ok(id) = wiki.create(db, subject, statements, person:)
  let assert Ok(Nil) = erasure.person(db, person)
  assert titles(db, person, EverySection, "") == []
  let assert Ok(Page(history: [current], ..)) =
    wiki.read(db, id, scopes: [team], sections: EverySection)
  assert current.author == "erased"
  assert list.map(current.statements, fn(one) { one.text }) == ["kept"]
}
