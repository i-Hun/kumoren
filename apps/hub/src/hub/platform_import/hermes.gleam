//// The command `import-hermes PERSON_ID FILE`: the conversations of a sessions
//// export of Hermes, or the skills and the memory of a profile archive, for one
//// person here. All of it is one transaction, as the import of a platform is,
//// and a later export adds what is new.

import gleam/bit_array
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/config
import hub/platform_import/conversations
import hub/platform_import/drafts
import hub/platform_import/file
import hub/platform_import/hermes_profile.{type Profile} as profile
import hub/platform_import/hermes_sessions as sessions
import hub/platform_import/part.{
  type Part, type People, type Stopped, Known, Part, Stopped,
}
import hub/platform_import/report.{type Report, LeftOut, Moved, Present}
import hub/platform_import/run.{type Failure}
import hub/skill_archive
import memory
import people
import pog
import simplifile
import skill_hub
import storage

/// In bytes, of an archive unpacked. It is read into the memory of the pod.
const limit_unpacked = 200_000_000

const limit_entries = 100_000

/// What the file holds.
pub type Export {
  Sessions(List(file.Conversation))
  Profiled(Profile)
}

pub fn command(
  db: pog.Connection,
  person_id: String,
  path: String,
) -> Result(String, Failure) {
  use bytes <- result.try(
    simplifile.read_bits(path) |> result.map_error(run.FileNotRead(path, _)),
  )
  use export <- result.try(read(bytes))
  let model =
    config.command_setting(fn(get) { get("KUMONREN_MODEL") })
    |> option.then(fn(name) {
      case name {
        "" -> None
        _ -> Some(name)
      }
    })
  import_export(db, person_id, export, model) |> result.map(report.to_string)
}

/// A profile archive is compressed, a sessions export is text.
pub fn read(bytes: BitArray) -> Result(Export, Failure) {
  case bytes {
    <<0x1f, 0x8b, _:bytes>> ->
      skill_archive.read_export(
        bytes,
        unpacked: limit_unpacked,
        entries: limit_entries,
        file: fn(path, body) { #(path, body) },
      )
      |> result.map(fn(files) { Profiled(profile.read(files)) })
      |> result.map_error(fn(found) { run.BadExport(found.reason) })
    _ -> {
      use text <- result.try(
        bit_array.to_string(bytes)
        |> result.replace_error(run.BadExport(
          "it is neither a .tar.gz archive nor text",
        )),
      )
      sessions.read(text)
      |> result.map(Sessions)
      |> result.map_error(fn(found) {
        run.BadExport(
          "line " <> int.to_string(found.line) <> " is not a session",
        )
      })
    }
  }
}

/// `db` is a pool. `model` is that of the imported conversations.
pub fn import_export(
  db: pog.Connection,
  person_id: String,
  export: Export,
  model: Option(String),
) -> Result(Report, Failure) {
  use Nil <- result.try(known(db, person_id))
  use model <- result.try(case model, export {
    Some(model), Sessions(_) | Some(model), Profiled(_) -> Ok(model)
    None, Profiled(_) | None, Sessions([]) -> Ok("")
    None, Sessions([_, ..]) -> Error(run.ModelNotSet)
  })
  storage.long_transaction(
    db,
    on_failure: fn(failure) {
      run.Broken(Stopped("database: " <> string.inspect(failure)))
    },
    run: fn(tx) {
      use #(in_file, imported) <- result.try(
        case export {
          Sessions(found) -> talks(tx, person_id, found, model)
          Profiled(found) -> kept(tx, person_id, found)
        }
        |> result.map_error(run.Broken),
      )
      let report =
        report.Report(
          source: "Hermes",
          in_file:,
          entries: imported.entries,
          notes: imported.notes,
        )
      report.check(report)
      |> result.replace(report)
      |> result.map_error(run.Unexplained)
    },
  )
}

fn known(db: pog.Connection, person_id: String) -> Result(Nil, Failure) {
  case people.find_person(people.postgres(db), person_id:) {
    Ok(_) -> Ok(Nil)
    Error(people.UnknownPerson) -> Error(run.UnknownPerson(person_id))
    Error(people.NotSignedIn as refusal)
    | Error(people.AttemptRefused as refusal)
    | Error(people.ProviderRefused(..) as refusal)
    | Error(people.PersonDisabled as refusal)
    | Error(people.AwaitingApproval as refusal)
    | Error(people.LocalUser as refusal)
    | Error(people.TryAgain(..) as refusal)
    | Error(people.Failed(..) as refusal) ->
      Error(run.Broken(Stopped("people: " <> string.inspect(refusal))))
  }
}

/// Where a record of this person came from, for its id here.
fn source(person_id: String) -> String {
  "hermes:" <> person_id
}

fn owner(person_id: String) -> People {
  dict.from_list([#(sessions.owner, Ok(Known(person_id, False)))])
}

fn exported(
  person_id: String,
  conversations: List(file.Conversation),
  skills: List(file.Skill),
) -> file.File {
  file.File(
    source: source(person_id),
    people: [],
    conversations:,
    chat_links: [],
    handled_posts: [],
    tasks: [],
    skills:,
    refused: [],
  )
}

type Counted =
  #(List(#(report.Section, Int)), Part)

fn talks(
  tx: pog.Connection,
  person_id: String,
  found: List(file.Conversation),
  model: String,
) -> Result(Counted, Stopped) {
  let messages =
    list.fold(found, 0, fn(sum, one) { sum + list.length(one.messages) })
  use part <- result.map(conversations.run(
    tx,
    exported(person_id, found, []),
    owner(person_id),
    model,
  ))
  #(
    [
      #(report.Conversations, list.length(found)),
      #(report.Messages, messages),
    ],
    part,
  )
}

fn kept(
  tx: pog.Connection,
  person_id: String,
  found: Profile,
) -> Result(Counted, Stopped) {
  let #(skills, unreadable, left_files) =
    list.fold(found.skills, #([], [], []), fn(taken, skill) {
      let #(skills, unreadable, left_files) = taken
      case skill_hub.read_package(skill.entries, under: skill.directory) {
        Ok(package) -> {
          let read =
            list.map(package.skills, fn(one) {
              file.Skill(
                scope: file.Personal,
                name: one.name,
                author: sessions.owner,
                files: list.map(one.files, fn(found) {
                  file.SkillFile(found.path, found.text)
                }),
              )
            })
          let left =
            list.map(package.left_out, fn(left) {
              "file "
              <> part.quoted(skill.directory <> "/" <> left.path)
              <> " was not taken: "
              <> left.reason
            })
          #(
            list.append(skills, read),
            unreadable,
            list.append(left_files, left),
          )
        }
        Error(refusal) -> #(
          skills,
          [
            part.entry(report.Skills, skill.directory, LeftOut(refusal.code)),
            ..unreadable
          ],
          left_files,
        )
      }
    })
  use drafted <- result.try(drafts.run(
    tx,
    exported(person_id, [], skills),
    owner(person_id),
  ))
  use remembered <- result.map(
    list.try_map(found.memory, remember(tx, person_id, _)),
  )
  let notes =
    list.flatten([
      left_files,
      case found.bundled {
        0 -> []
        count -> [
          int.to_string(count) <> " skills that come with Hermes were not taken",
        ]
      },
      list.map(found.left, fn(name) { name <> " was not taken: " <> why(name) }),
    ])
  #(
    [
      #(report.Skills, list.length(skills) + list.length(unreadable)),
      #(report.MemoryRecords, list.length(found.memory)),
    ],
    part.join([
      drafted,
      Part(list.append(list.reverse(unreadable), remembered), notes),
    ]),
  )
}

fn why(name: String) -> String {
  case name {
    "SOUL.md" ->
      "what should hold for the person goes on the page `Your instructions`"
    "cron/jobs.json" ->
      "no work starts at a time because of an import: make the schedules here"
    _ -> "settings and keys of another platform are not taken over"
  }
}

/// One entry of the memory of Hermes as a record of the person.
fn remember(
  tx: pog.Connection,
  person_id: String,
  text: String,
) -> Result(report.Entry, Stopped) {
  let entry = fn(fate) {
    part.entry(report.MemoryRecords, string.slice(text, 0, 40), fate)
  }
  let added =
    memory.add(
      memory.postgres(tx),
      person: person_id,
      record_id: part.key(source(person_id), ["memory", text]),
      text:,
    )
  case added {
    Ok(memory.Applied) -> Ok(entry(Moved))
    Ok(memory.Repeated) -> Ok(entry(Present))
    Error(memory.Invalid(field:)) ->
      Ok(entry(LeftOut("its " <> field <> " is not allowed")))
    Error(memory.IdReused) -> Ok(entry(Present))
    Error(memory.NotFound as refusal)
    | Error(memory.Denied as refusal)
    | Error(memory.IndexNotReady as refusal)
    | Error(memory.Deleted as refusal)
    | Error(memory.TryAgain(..) as refusal)
    | Error(memory.Failed(..) as refusal) ->
      Error(Stopped("memory: " <> string.inspect(refusal)))
  }
}
