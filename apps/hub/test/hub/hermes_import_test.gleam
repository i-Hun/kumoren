//// The import of an export of Hermes on a real database: what of its sessions
//// and of its profile arrives for one person, and that a repeat adds nothing.

import gleam/json.{type Json}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/platform_import/hermes
import hub/platform_import/report.{type Report, LeftOut, Moved, Present}
import hub/platform_import/run as platform_import
import hub/skill_packages
import hub/support
import memory
import people
import pog
import skill_hub

fn import_bytes(db: pog.Connection, bytes: BitArray) -> Report {
  let assert Ok(export) = hermes.read(bytes)
  let assert Ok(done) =
    hermes.import_export(db, people.local_user.id, export, Some(support.model))
  done
}

fn fates(done: Report, section: report.Section) -> List(report.Fate) {
  list.filter_map(done.entries, fn(entry) {
    case entry.section == section {
      True -> Ok(entry.fate)
      False -> Error(Nil)
    }
  })
}

fn row(id: Int, role: String, content: Json, seen: Bool) -> Json {
  json.object([
    #("id", json.int(id)),
    #("session_id", json.string("s")),
    #("role", json.string(role)),
    #("content", content),
    #("timestamp", json.float(1_740_823_200.5)),
    #(
      "active",
      json.int(case seen {
        True -> 1
        False -> 0
      }),
    ),
    #("compacted", json.int(0)),
  ])
}

fn said(text: String) -> Json {
  json.string(text)
}

fn session(id: String) -> String {
  json.object([
    #("id", json.string(id)),
    #("title", json.string("Printer")),
    #("source", json.string("cli")),
    #(
      "messages",
      json.preprocessed_array([
        row(1, "user", said("Where is the printer?"), True),
        row(2, "assistant", json.null(), True),
        row(3, "tool", said("secret of a tool"), True),
        row(4, "assistant", said("On the second floor."), True),
        row(5, "user", said("A question that was taken back"), False),
        row(
          6,
          "user",
          json.preprocessed_array([
            json.object([
              #("type", json.string("text")),
              #("text", json.string("And the toner?")),
            ]),
          ]),
          True,
        ),
        row(7, "assistant", said("In the cupboard."), True),
        row(8, "user", said("Never answered"), True),
      ]),
    ),
  ])
  |> json.to_string
}

pub fn the_turns_of_a_session_arrive_once_test() -> Nil {
  use db <- support.with_database
  let id = skill_packages.fresh()
  let bytes = <<session(id):utf8, "\n":utf8>>
  let done = import_bytes(db, bytes)
  assert fates(done, report.Conversations) == [Moved]
  assert fates(done, report.Messages)
    == [Moved, Moved, LeftOut("it has no answer")]
  let again = import_bytes(db, bytes)
  assert fates(again, report.Conversations) == [Present]
  assert list.take(fates(again, report.Messages), 2) == [Present, Present]
}

pub fn a_profile_gives_its_own_skills_and_its_memory_test() -> Nil {
  use db <- support.with_database
  let own = skill_packages.fresh()
  let theirs = skill_packages.fresh()
  let noted = "The office printer is on floor " <> own
  let archive =
    skill_packages.tar_gz([
      skill_packages.item(
        "default/skills/.bundled_manifest",
        theirs <> ":0123456789abcdef\n",
      ),
      skill_packages.item(
        "default/skills/office/" <> own <> "/SKILL.md",
        skill_packages.instructions(own),
      ),
      skill_packages.item(
        "default/skills/office/" <> own <> "/run.sh",
        "echo hi\n",
      ),
      skill_packages.item(
        "default/skills/notes/" <> theirs <> "/SKILL.md",
        skill_packages.instructions(theirs),
      ),
      skill_packages.item(
        "default/memories/MEMORY.md",
        noted <> "\n§\nPrefers tea " <> own,
      ),
      skill_packages.item("default/SOUL.md", "Be brief."),
      skill_packages.item("default/config.yaml", "model: secret"),
    ])
  let done = import_bytes(db, archive)
  assert fates(done, report.Skills) == [Moved]
  assert fates(done, report.MemoryRecords) == [Moved, Moved]
  let notes = string.join(done.notes, "\n")
  assert string.contains(notes, "run.sh\" was not taken: script")
  assert string.contains(notes, "1 skills that come with Hermes")
  assert string.contains(notes, "SOUL.md was not taken")
  assert string.contains(notes, "config.yaml was not taken")
  let scope = "personal/" <> people.local_user.id
  let assert Ok(found) =
    skill_hub.inspect(
      skill_hub.postgres(db),
      scopes: [scope],
      scope:,
      name: own,
      version: 1,
    )
  assert list.map(found.files, fn(file) { file.path }) == ["SKILL.md"]
  let assert Ok(records) =
    memory.records(memory.postgres(db), person: people.local_user.id)
  assert list.any(records, fn(record) { record.text == noted })
  let again = import_bytes(db, archive)
  assert fates(again, report.Skills) == [Present]
  assert fates(again, report.MemoryRecords) == [Present, Present]
}

pub fn what_is_no_export_and_who_is_nobody_import_nothing_test() -> Nil {
  use db <- support.with_database
  assert hermes.read(<<"{\"id\":1}":utf8>>)
    == Error(platform_import.BadExport("line 1 is not a session"))
  let assert Error(platform_import.BadExport(_)) =
    hermes.read(<<0x1f, 0x8b, 0, 1, 2>>)
  let assert Error(platform_import.BadExport(_)) = hermes.read(<<0xff, 0xfe>>)
  let assert Ok(export) = hermes.read(<<session("a"):utf8>>)
  assert hermes.import_export(db, "nobody", export, Some(support.model))
    == Error(platform_import.UnknownPerson("nobody"))
  assert hermes.import_export(db, people.local_user.id, export, None)
    == Error(platform_import.ModelNotSet)
}
