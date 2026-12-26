//// Erasure on PostgreSQL (ADR-0103): a text goes through a conversation, and
//// afterwards no table of the database holds it.

import audit
import erasure
import files
import gleam/bit_array
import gleam/dynamic/decode
import gleam/http.{Delete}
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleam/time/timestamp
import hub/api_session_support
import hub/company
import hub/context.{type Context, Context}
import hub/conversation_list_support
import hub/erase
import hub/maintenance
import hub/operator
import hub/question_support
import hub/restore
import hub/retention_setting
import hub/support.{type Turn}
import memory
import models
import people
import pog
import sessions
import skill_hub
import task_assignments
import tasks
import triggers
import wisp/simulate

/// The tables in which a row holds the text somewhere, as `schema.table`.
fn holding(db: pog.Connection, text: String) -> List(String) {
  let row = decode.at([0], decode.string)
  let assert Ok(found) =
    pog.query(
      "select t.table_schema || '.' || t.table_name
       from information_schema.tables t
       where t.table_type = 'BASE TABLE'
         and t.table_schema not in ('pg_catalog', 'information_schema')
         and position($1 in query_to_xml(
           format('select r::text from %I.%I r', t.table_schema, t.table_name),
           false, false, '')::text) > 0
       order by 1",
    )
    |> pog.parameter(pog.text(text))
    |> pog.returning(row)
    |> pog.execute(db)
  found.rows
}

fn with_hub(run: fn(Context, pog.Connection, String) -> Nil) -> Nil {
  use db <- support.with_database
  // Letters and digits only, so that no table stores it escaped.
  let marker = support.fresh("erasemarker") |> string.replace("-", "x")
  let answering =
    models.provider(fn(_) {
      Ok(models.Answer(
        model: support.configuration().model,
        output: marker <> " from the model",
        input_tokens: 100,
        output_tokens: 10,
        cached_input_tokens: 0,
        cache_write_tokens: 0,
      ))
    })
  let context =
    Context(
      ..support.hub(db, Some(answering)),
      send: Some(fn(_) { Ok("sent") }),
      approval_seconds: 600,
    )
  support.drain(context)
  run(support.in_sandbox(context, support.fresh("box")), db, marker)
}

fn event(kind: String, fields: List(#(String, json.Json))) -> json.Json {
  json.object([#("kind", json.string(kind)), ..fields])
}

fn claim(context: Context, session: String, text: String) -> Turn {
  let assert #(202, _) = support.message(context, session, text)
  let #(claim_key, body) = support.claim_until(context, text, 1000)
  support.Turn(
    id: support.text_of(body, "turn_id"),
    token: support.text_of(body, "token"),
    claim_key:,
  )
}

/// A file, a journal, a saved model answer and a question, all with the text.
/// The turn then waits for its person, so erasure has to stop it.
fn talk(context: Context, session: String, marker: String) -> Turn {
  // The local user names a conversation by its id.
  let assert Ok(_) =
    files.attach(
      context.db,
      context.bucket,
      session_id: session,
      person_id: people.local_user.id,
      name: marker <> ".txt",
      content: bit_array.from_string(marker),
    )
  let turn = claim(context, session, marker <> " question")
  let assert #(200, _) =
    support.call(context, turn, turn.token, "events", "e-1", [
      #(
        "events",
        json.preprocessed_array([
          event("user", [#("text", json.string(marker <> " asked"))]),
        ]),
      ),
    ])
  let assert #(200, _) =
    support.call(
      context,
      turn,
      turn.token,
      "model-calls",
      "m-1",
      support.model_body(context.model),
    )
  question_support.waits(
    context,
    turn,
    "{\"question\":\""
      <> marker
      <> "?\",\"options\":[\""
      <> marker
      <> "\",\"no\"],\"default\":\"no\",\"wait_minutes\":30}",
  )
  turn
}

fn remove(context: Context, session: String) -> #(Int, String) {
  let request =
    simulate.request(Delete, "/api/v1/sessions/" <> session <> "/content")
    |> simulate.header("authorization", "Bearer " <> support.access_token)
  support.send(context, request)
}

pub fn a_deleted_conversation_leaves_no_text_in_the_database_test() -> Nil {
  use context, db, marker <- with_hub
  let session = support.fresh("s")
  let _ = talk(context, session, marker)
  let before = holding(db, marker)
  use table <- list.each([
    "files.file", "history.event", "models.answer", "questions.question",
    "sessions.message",
  ])
  assert list.contains(before, table)

  assert remove(context, session) == #(204, "")
  assert holding(db, marker) == []
  // A repeat finds nothing more to do.
  assert remove(context, session) == #(204, "")
  let #(_, body) = support.read(context, session)
  assert !string.contains(body, marker)
}

pub fn an_older_copy_is_erased_again_test() -> Nil {
  use context, db, marker <- with_hub
  let session = support.fresh("s")
  let _ = talk(context, session, marker)
  // As in a rights file of a later day, which the restored database lacks.
  let later = erasure.Tombstone(erasure.Conversation(session), 1)

  let assert Ok(1) = erase.again(db, [later])
  assert holding(db, marker) == []
  let assert Ok(0) = erase.again(db, [later])
  let assert Ok(rights) = restore.rights_now(db)
  assert string.contains(rights, "erased\tconversation\t" <> session <> "\t")
}

pub fn a_person_is_erased_by_the_command_test() -> Nil {
  use context, db, marker <- with_hub
  let #(context, _, member) =
    api_session_support.company(context, "Erased " <> support.fresh("p"))
  let person = find(context, member)
  let _ = conversation_list_support.say(context, person, None, "plans", marker)
  let assert Ok(_) =
    memory.add(
      memory.postgres(db),
      person: member,
      record_id: support.fresh("record"),
      text: marker <> " remembered",
    )
  let assert Ok(_) =
    tasks.create(
      context.tasks,
      board_id: "person/" <> member,
      task_id: support.fresh("task"),
      title: marker,
      body: marker <> " to do",
      acceptance: task_assignments.no_review,
      parents: [],
      assignee: None,
    )
  let assert Ok(_) =
    triggers.create(
      db,
      person_id: member,
      draft: triggers.draft(
        None,
        "daily",
        marker <> " every day",
        None,
        triggers.cron("0 9 * * *", "UTC"),
        None,
        triggers.kept,
      ),
      now: now(),
    )
  let assert Ok(_) =
    skill_hub.save_draft(
      skill_hub.postgres(db),
      scopes: ["personal/" <> member],
      scope: "personal/" <> member,
      name: "own-way",
      version: 1,
      files: [
        skill_hub.File(
          "SKILL.md",
          "---\nname: own-way\ndescription: "
            <> marker
            <> "\n---\n"
            <> marker
            <> " step\n",
        ),
      ],
      seen: None,
      person: member,
    )
  // Their WhatsApp account, whose number only this row holds.
  let account = support.fresh("whatsapp")
  let assert Ok(_) =
    pog.query(
      "with linked as (
         insert into mattermost.account (mattermost_user_id, person_id)
         values ($1, $2)
       )
       insert into mattermost.whatsapp_chat (channel_id, phone, written_ms)
       values ($1, $3, 1)",
    )
    |> pog.parameter(pog.text(account))
    |> pog.parameter(pog.text(member))
    |> pog.parameter(pog.text(marker))
    |> pog.execute(db)
  assert list.contains(holding(db, marker), "mattermost.whatsapp_chat")

  let assert Ok(said) = operator.run(db, operator.Erase(member))
  assert string.contains(said, "1 conversations")
  assert holding(db, marker) == []
  let assert Ok(disks) = erasure.pending_disks(db)
  assert list.contains(disks, member)
  let assert Ok(Nil) = erasure.disk_removed(db, member)
  Nil
}

pub fn only_an_administrator_erases_a_person_over_the_api_test() -> Nil {
  use context, _, _ <- with_hub
  let #(context, _, member) =
    api_session_support.company(context, "Stays " <> support.fresh("p"))
  let person = find(context, member)
  let request = simulate.request(Delete, "/")
  let answer =
    conversation_list_support.call(
      context,
      person,
      Delete,
      "people/{id}/content",
      [member],
      request,
    )
  assert answer == #(403, "{\"error\":\"forbidden\"}")
  assert operator.parse(["erase", member]) == Ok(operator.Erase(member))
}

pub fn an_unknown_person_is_not_erased_test() -> Nil {
  use db <- support.with_database
  let turns = sessions.postgres_turns(db)
  assert erase.person(
      db,
      turns,
      support.fresh("nobody"),
      by: audit.Installation,
    )
    == Error(erase.UnknownPerson)
}

pub fn fresh_conversations_outlive_the_retention_period_test() -> Nil {
  use context, db, marker <- with_hub
  let session = support.fresh("s")
  let _ =
    conversation_list_support.say(
      context,
      people.local_user,
      None,
      session,
      marker,
    )
  let retention =
    retention_setting.Retention(
      conversation_days: Some(3650),
      memory_days: Some(3650),
    )
  run_retention(context, db, retention)
  assert holding(db, marker) != []
}

pub fn conversations_past_the_retention_period_go_test() -> Nil {
  use context, db, marker <- with_hub
  let session = support.fresh("s")
  let _ =
    conversation_list_support.say(
      context,
      people.local_user,
      None,
      session,
      marker,
    )
  // As if it were said long ago. Only this conversation is made old.
  let assert Ok(_) =
    pog.query(
      "with aged as (
         update sessions.message set created_at = now() - interval '900 days'
         where session_id = $1
       )
       update sessions.session set created_at = now() - interval '900 days'
       where session_id = $1",
    )
    |> pog.parameter(pog.text(session))
    |> pog.execute(db)
  let retention =
    retention_setting.Retention(conversation_days: Some(800), memory_days: None)
  run_retention(context, db, retention)
  assert holding(db, marker) == []
}

fn run_retention(
  context: Context,
  db: pog.Connection,
  retention: retention_setting.Retention,
) -> Nil {
  let assert Ok(task) =
    list.find(maintenance.tasks(retention), fn(task) {
      task.name == "maintenance_retention"
    })
  let assert Ok(_) = task.run(db, context.bucket)
  Nil
}

pub fn retention_periods_are_days_or_nothing_test() -> Nil {
  let read = fn(value) {
    retention_setting.read(fn(name) {
      case name {
        "KUMONREN_KEEP_CONVERSATIONS_DAYS" -> value
        _ -> None
      }
    })
  }
  assert read(None) == Ok(retention_setting.keep_all)
  assert read(Some("")) == Ok(retention_setting.keep_all)
  assert read(Some("30")) == Ok(retention_setting.Retention(Some(30), None))
  assert read(Some("0"))
    == Error(company.Invalid("KUMONREN_KEEP_CONVERSATIONS_DAYS"))
}

fn find(context: Context, id: String) -> people.Person {
  let assert Ok(everybody) = people.everybody(context.people)
  let assert Ok(listed) =
    list.find(everybody, fn(listed) { listed.person.id == id })
  listed.person
}

fn now() -> Int {
  timestamp.system_time()
  |> timestamp.to_unix_seconds_and_nanoseconds
  |> fn(parts) { parts.0 }
}
