//// The import of another platform on a real database, through the command's
//// own steps: what arrives, that nothing starts and that a repeat adds only
//// what is new.

import exception
import gleam/json.{type Json}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/autonomy
import hub/company_people
import hub/operator
import hub/platform_import/file
import hub/platform_import/report.{type Report, type Section, LeftOut, Moved}
import hub/platform_import/run
import hub/support
import hub/team_board/goal_loop
import hub/team_board/settle
import mattermost
import people
import person_imports
import pog
import rights
import sessions
import skill_hub
import task_assignments
import tasks

const issuer = "https://old.example"

const at = "2025-03-01T10:00:00Z"

fn setting() -> run.Setting {
  run.Setting(
    model: Some(support.model),
    autonomy: autonomy.Full,
    hub: run.Hub(agent: "agent", chat_overlap_ms: 1000),
  )
}

/// A file of this source with these sections.
fn text(source: String, sections: List(#(String, List(Json)))) -> String {
  json.object([
    #("format", json.string("kumonren-import")),
    #("version", json.int(1)),
    #("source", json.string(source)),
    ..list.map(sections, fn(section) {
      #(section.0, json.preprocessed_array(section.1))
    })
  ])
  |> json.to_string
}

fn import_file(
  db: pog.Connection,
  source: String,
  sections: List(#(String, List(Json))),
) -> Report {
  let assert Ok(read) = file.read(text(source, sections))
  let assert Ok(done) = run.run(db, read, setting())
  done
}

fn person(id: String, subject: String, shut_out: Bool) -> Json {
  json.object([
    #("id", json.string(id)),
    #("issuer", json.string(issuer)),
    #("subject", json.string(subject)),
    #("name", json.string(id)),
    #("shut_out", json.bool(shut_out)),
  ])
}

fn message(id: String, text: String, answer: String) -> Json {
  json.object([
    #("id", json.string(id)),
    #("at", json.string(at)),
    #("text", json.string(text)),
    #("answer", json.string(answer)),
  ])
}

fn conversation(
  id: String,
  person: String,
  team: option.Option(String),
  messages: List(Json),
) -> Json {
  json.object([
    #("id", json.string(id)),
    #("person", json.string(person)),
    #("team", json.nullable(team, json.string)),
    #("title", json.string("Title of " <> id)),
    #("messages", json.preprocessed_array(messages)),
  ])
}

fn task(
  id: String,
  team: String,
  status: String,
  assignee: option.Option(String),
  waits_for: List(String),
) -> Json {
  json.object([
    #("id", json.string(id)),
    #("team", json.string(team)),
    #("title", json.string("Task " <> id)),
    #("status", json.string(status)),
    #("assignee", json.nullable(assignee, json.string)),
    #("waits_for", json.array(waits_for, json.string)),
  ])
}

fn skill(team: String, name: String) -> Json {
  let body = "---\nname: " <> name <> "\ndescription: Refunds.\n---\nAsk.\n"
  json.object([
    #("scope", json.string("team/" <> team)),
    #("name", json.string(name)),
    #("author", json.string("ann")),
    #(
      "files",
      json.preprocessed_array([
        json.object([
          #("path", json.string("SKILL.md")),
          #("text", json.string(body)),
        ]),
      ]),
    ),
  ])
}

/// How many records of a section were moved, were here and were left out.
fn fates(done: Report, section: Section) -> #(Int, Int, Int) {
  list.filter(done.entries, fn(entry) { entry.section == section })
  |> list.fold(#(0, 0, 0), fn(sum, entry) {
    case entry.fate {
      Moved -> #(sum.0 + 1, sum.1, sum.2)
      report.Present -> #(sum.0, sum.1 + 1, sum.2)
      LeftOut(_) -> #(sum.0, sum.1, sum.2 + 1)
    }
  })
}

fn here(db: pog.Connection, subject: String) -> people.Listed {
  let assert Ok(everybody) = people.everybody(people.postgres(db))
  let assert Ok(listed) =
    list.find(everybody, fn(listed) { listed.person.subject == subject })
  listed
}

fn session_of(db: pog.Connection, person: String, title: String) -> String {
  let assert Ok(owned) = rights.sessions_of_person(db, person)
  let assert Ok(page) =
    sessions.conversations.page_of(
      db,
      list.map(owned, fn(owned) { owned.0 }),
      None,
      10,
    )
  let assert Ok(found) =
    list.find(page.entries, fn(entry) { entry.title == title })
  found.session_id
}

fn entries(db: pog.Connection, session_id: String) -> List(sessions.Entry) {
  let assert Ok(entries) =
    sessions.read_session(sessions.postgres_turns(db), session_id:)
  entries
}

fn board(db: pog.Connection, team: String) -> List(tasks.Task) {
  let assert Ok(found) =
    tasks.list(tasks.postgres(db), board_id: "team/" <> team)
  found
}

fn status(found: List(tasks.Task), name: String) -> tasks.Status {
  let assert Ok(task) =
    list.find(found, fn(task) { task.title == "Task " <> name })
  task.status
}

/// The floor of an import would hide the posts of other tests of the bot.
fn forgetting_the_floor(db: pog.Connection, run: fn() -> Nil) -> Nil {
  use <- exception.defer(fn() {
    let assert Ok(_) =
      pog.query("delete from mattermost.restored") |> pog.execute(db)
    Nil
  })
  run()
}

pub fn a_platform_is_moved_once_and_nothing_starts_test() -> Nil {
  use db <- support.with_database
  use <- forgetting_the_floor(db)
  use admin <- company_people.with_administrator(db)
  let member = company_people.someone(db, "Member").id
  let team = company_people.team_of(db, admin, member)
  let source = support.fresh("old-")
  let ann = support.fresh("ann-")
  let bob = support.fresh("bob-")
  let account = support.fresh("account")
  let post = support.fresh("post")
  let skill_name = "refunds-" <> string.drop_start(team, 2)
  let people_of_file = [
    person("ann", ann, False),
    person("bob", bob, True),
  ]
  let first_messages = [
    message("m1", "Where is the printer?", "On the second floor."),
    message("m2", "Which room?", "Room 12."),
    message("m3", "Nobody answered this", ""),
  ]
  let conversations = [
    conversation("c1", "ann", None, first_messages),
    conversation("c2", "ann", Some(team), [message("m1", "Plan?", "Done.")]),
    conversation("c3", "ann", Some("nowhere"), [message("m1", "Hi", "Hi")]),
  ]
  let sections = fn(conversations: List(Json)) {
    [
      #("people", people_of_file),
      #("conversations", conversations),
      #("chat_links", [
        json.object([
          #("person", json.string("ann")),
          #("account", json.string(account)),
        ]),
        json.object([
          #("person", json.string("bob")),
          #("account", json.string(account <> "b")),
        ]),
      ]),
      #("handled_posts", [
        json.object([
          #("post", json.string(post)),
          #("channel", json.string("channel")),
          #("account", json.string(account)),
        ]),
      ]),
      #("tasks", [
        task("t2", team, "open", Some("ann"), ["t1"]),
        task("t1", team, "done", None, []),
        task("t3", team, "cancelled", None, []),
        task("t4", team, "open", Some("agent"), []),
        task("t5", team, "done", Some("agent"), ["t4"]),
        task("t6", team, "done", None, ["t1"]),
      ]),
      #("skills", [skill(team, skill_name)]),
      #("roles", [json.object([]), json.object([])]),
    ]
  }

  let done = import_file(db, source, sections(conversations))
  assert fates(done, report.People) == #(2, 0, 0)
  assert fates(done, report.Conversations) == #(2, 0, 1)
  assert fates(done, report.Messages) == #(3, 0, 2)
  assert fates(done, report.ChatLinks) == #(1, 0, 1)
  assert fates(done, report.HandledPosts) == #(1, 0, 0)
  assert fates(done, report.Tasks) == #(6, 0, 0)
  // A done task does not wait for an open one.
  assert fates(done, report.TaskLinks) == #(2, 0, 1)
  assert fates(done, report.Skills) == #(1, 0, 0)
  assert fates(done, report.Never("roles")) == #(0, 0, 2)
  let shown = report.to_string(done)
  assert string.contains(shown, "messages: 5 in the file, 3 moved")
  assert string.contains(shown, "it has no answer")
  assert string.contains(shown, "there is no team \"nowhere\" here")

  // Nobody is let in, and who was shut out stays out.
  let listed = here(db, ann)
  assert listed.status == people.Waiting
  assert here(db, bob).status == people.Disabled
  let id = listed.person.id
  assert rights.scopes(rights.postgres(db), person: id, action: rights.Write)
    == Ok(["personal/" <> id])

  let store = mattermost.postgres(db)
  assert mattermost.person_of(store, account) == Ok(Some(id))
  assert mattermost.person_of(store, account <> "b") == Ok(None)
  assert mattermost.is_handled(store, post) == Ok(True)
  let assert Ok(floor) = mattermost.floor(store)
  assert floor > 1_700_000_000_000

  // Every turn of the conversations is over.
  let session = session_of(db, id, "Title of c1")
  assert list.map(entries(db, session), fn(entry) { entry.text })
    == ["Where is the printer?", "Which room?"]
  assert list.map(entries(db, session), fn(entry) {
      option.map(entry.turn, fn(turn) { turn.state })
    })
    == [
      Some(sessions.Done(answer: "On the second floor.", private_draft: "")),
      Some(sessions.Done(answer: "Room 12.", private_draft: "")),
    ]

  // No card starts: not one by the loops of the board either.
  let context = support.hub(db, None)
  goal_loop.pass(context)
  settle.pass(context)
  let cards = board(db, team)
  assert status(cards, "t1") == tasks.Done
  assert status(cards, "t2") == tasks.Ready
  assert status(cards, "t3") == tasks.Cancelled
  assert status(cards, "t4") == tasks.Ready
  assert status(cards, "t5") == tasks.Done
  assert status(cards, "t6") == tasks.Done
  let assert Ok(agents) = list.find(cards, fn(card) { card.title == "Task t4" })
  assert task_assignments.attempts(
      tasks.postgres(db),
      board_id: "team/" <> team,
      task_id: agents.task_id,
    )
    == Ok([])

  let assert Ok(draft) =
    skill_hub.inspect(
      skill_hub.postgres(db),
      scopes: ["team/" <> team],
      scope: "team/" <> team,
      name: skill_name,
      version: 1,
    )
  assert draft.findings == []

  // The same file again adds nothing.
  let again = import_file(db, source, sections(conversations))
  assert fates(again, report.People) == #(0, 2, 0)
  assert fates(again, report.Conversations) == #(0, 2, 1)
  assert fates(again, report.Messages) == #(0, 3, 2)
  assert fates(again, report.ChatLinks) == #(0, 1, 1)
  assert fates(again, report.HandledPosts) == #(0, 1, 0)
  assert fates(again, report.Tasks) == #(0, 6, 0)
  assert fates(again, report.TaskLinks) == #(0, 2, 1)
  assert fates(again, report.Skills) == #(0, 1, 0)
  assert list.length(entries(db, session)) == 2
  assert list.length(board(db, team)) == 6

  // The person goes on in the conversation, with what was said before.
  let assert Ok(sessions.Accepted(3)) =
    context.accept_message(session, support.fresh("r-"), "And now?", id)
  let assert [_, _, last] = entries(db, session)
  let assert Some(sessions.Turn(turn_id:, state: sessions.Running)) = last.turn
  let assert Ok(before) = sessions.prior_exchanges(db, turn_id)
  assert list.map(before.exchanges, fn(exchange) { exchange.2 })
    == ["On the second floor.", "Room 12."]
  let assert Ok(sessions.StoppedNow) =
    sessions.stop_turn(context.turns, session_id: session, turn_id:)

  // A later file: what is new is added, but not after what was written here.
  let later = [
    conversation("c1", "ann", None, [
      message("m4", "Said later there", "Yes."),
      ..first_messages
    ]),
    conversation("c2", "ann", Some(team), [
      message("m1", "Plan?", "Done."),
      message("m2", "And then?", "Nothing."),
    ]),
  ]
  let added = import_file(db, source, sections(later))
  assert fates(added, report.Messages) == #(1, 3, 2)
  assert string.contains(
    report.to_string(added),
    "somebody has written there since",
  )
  assert list.length(entries(db, session)) == 3
}

pub fn an_import_that_stops_leaves_nothing_test() -> Nil {
  use db <- support.with_database
  use <- forgetting_the_floor(db)
  let subject = support.fresh("eve-")
  let sections = [
    #("people", [person("eve", subject, False)]),
    #("conversations", [
      conversation("c1", "eve", None, [message("m1", "Hello", "Hi.")]),
    ]),
  ]
  let assert Ok(read) = file.read(text(support.fresh("old-"), sections))
  // The database refuses an empty name of a model, after people and messages.
  let broken = run.Setting(..setting(), model: Some(""))
  let assert Error(run.Broken(_)) = run.run(db, read, broken)
  let assert Ok(added) =
    person_imports.person(db, issuer:, subject:, name: "Eve", shut_out: False)
  assert added.new
  assert run.run(db, read, run.Setting(..setting(), model: None))
    == Error(run.ModelNotSet)
}

pub fn an_import_cannot_close_a_card_that_requires_evidence_test() -> Nil {
  use db <- support.with_database
  use <- forgetting_the_floor(db)
  use admin <- company_people.with_administrator(db)
  let team = company_people.team_of(db, admin, people.local_user.id)
  let card =
    json.object([
      #("id", json.string("closed")),
      #("team", json.string(team)),
      #("title", json.string("Export")),
      #("body", json.string("[evidence-required]\nInclude totals")),
      #("assignee", json.string("agent")),
      #("status", json.string("done")),
    ])
  let done = import_file(db, support.fresh("old-"), [#("tasks", [card])])
  assert fates(done, report.Tasks) == #(0, 0, 1)
  assert board(db, team) == []
}

pub fn only_the_documented_file_is_read_test() -> Nil {
  let read = fn(sections) { file.read(text("old", sections)) }
  let assert Ok(_) = read([])
  let assert Error(file.NotAsDocumented(expected:, ..)) =
    read([#("webhooks", [])])
  assert string.contains(expected, "webhooks")
  let assert Error(file.NotAsDocumented(path: "people.0", ..)) =
    read([
      #("people", [
        json.object([
          #("id", json.string("a")),
          #("issuer", json.string(issuer)),
          #("subject", json.string("a")),
          #("role", json.string("lead")),
        ]),
      ]),
    ])
  let assert Error(file.NotAsDocumented(..)) =
    read([#("tasks", [task("t", "x", "running", None, [])])])
  assert file.read("{") == Error(file.NotJson)
}

pub fn a_report_that_does_not_add_up_is_refused_test() -> Nil {
  let done =
    report.Report(
      source: "old",
      in_file: [#(report.People, 2)],
      entries: [report.Entry(report.People, "a", Moved)],
      notes: [],
    )
  assert report.check(done)
    == Error(report.Unexplained("people", in_file: 2, accounted: 1))
}

pub fn the_command_names_its_file_test() -> Nil {
  use db <- support.with_database
  assert operator.parse(["import", "f.json"]) == Ok(operator.Import("f.json"))
  let assert Error(failure) = operator.run(db, operator.Import("/no/such/file"))
  assert string.starts_with(
    operator.failure_to_string(failure),
    "nothing was imported: ",
  )
}

pub fn the_local_user_reads_and_goes_on_in_an_imported_conversation_test() -> Nil {
  use db <- support.with_database
  use <- forgetting_the_floor(db)
  let name = support.fresh("notes-")
  let local =
    json.object([
      #("id", json.string("me")),
      #("issuer", json.string("local")),
      #("subject", json.string("local")),
    ])
  let talk =
    json.object([
      #("id", json.string("c1")),
      #("person", json.string("me")),
      #("name", json.string(name)),
      #(
        "messages",
        json.preprocessed_array([message("m1", "Remember this", "I will.")]),
      ),
    ])
  let done =
    import_file(db, support.fresh("old-"), [
      #("people", [local]),
      #("conversations", [talk]),
    ])
  assert fates(done, report.People) == #(0, 1, 0)
  assert fates(done, report.Messages) == #(1, 0, 0)

  // As the web page does: read it, then write on.
  let context = support.hub(db, None)
  let #(status, body) = support.read(context, name)
  assert status == 200
  assert string.contains(body, "I will.")
  let assert #(202, _) = support.message(context, name, "And now?")
  let assert [_, sessions.Entry(turn: Some(turn), ..)] = entries(db, name)
  let assert Ok(sessions.StoppedNow) =
    sessions.stop_turn(context.turns, session_id: name, turn_id: turn.turn_id)
  Nil
}
