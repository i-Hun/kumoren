//// The import of another platform, the command `import FILE`. All of it is one
//// transaction: it is kept when every record of the file is accounted for, and
//// not at all otherwise.

import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/autonomy.{type Autonomy}
import hub/config
import hub/platform_import/board
import hub/platform_import/conversations
import hub/platform_import/drafts
import hub/platform_import/file
import hub/platform_import/part.{type Part, type Stopped, Part}
import hub/platform_import/people
import hub/platform_import/report.{type Report, LeftOut}
import mattermost_imports
import pog
import simplifile
import storage

/// What the hub knows that the import needs: names and numbers of other parts.
pub type Hub {
  Hub(
    /// The assignee that stands for the agent on a board.
    agent: String,
    /// How far the bot of the chat looks back behind a cursor.
    chat_overlap_ms: Int,
  )
}

/// What the import takes from the settings of the hub.
pub type Setting {
  Setting(
    /// The model of an imported conversation, the hub's own.
    model: Option(String),
    autonomy: Autonomy,
    hub: Hub,
  )
}

/// Why nothing was imported.
pub type Failure {
  FileNotRead(path: String, reason: simplifile.FileError)
  BadFile(file.Problem)
  BadSetting(name: String)
  /// The conversations of the file need the name of a model.
  ModelNotSet
  Broken(Stopped)
  Unexplained(report.Unexplained)
  /// Of an export of Hermes, whose person the operator names.
  UnknownPerson(id: String)
  /// The export of Hermes is not one, with why.
  BadExport(reason: String)
}

/// Reads the file and the settings, imports and gives the report.
pub fn command(
  db: pog.Connection,
  path: String,
  hub: Hub,
) -> Result(String, Failure) {
  use text <- result.try(
    simplifile.read(path) |> result.map_error(FileNotRead(path, _)),
  )
  use read <- result.try(file.read(text) |> result.map_error(BadFile))
  use autonomy <- result.try(
    config.command_setting(autonomy.read)
    |> result.map_error(fn(error) { BadSetting(error.name) }),
  )
  let model =
    config.command_setting(fn(get) { get("KUMONREN_MODEL") })
    |> option.then(fn(name) {
      case name {
        "" -> None
        _ -> Some(name)
      }
    })
  run(db, read, Setting(model:, autonomy:, hub:))
  |> result.map(report.to_string)
}

/// `db` is a pool. The transaction may take as long as the file asks.
pub fn run(
  db: pog.Connection,
  file: file.File,
  setting: Setting,
) -> Result(Report, Failure) {
  use model <- result.try(case setting.model, file.conversations {
    Some(model), _ -> Ok(model)
    None, [] -> Ok("")
    None, [_, ..] -> Error(ModelNotSet)
  })
  storage.long_transaction(
    db,
    on_failure: fn(failure) {
      Broken(part.Stopped("database: " <> string.inspect(failure)))
    },
    run: fn(tx) {
      use imported <- result.try(
        all(tx, file, model, setting) |> result.map_error(Broken),
      )
      let report =
        report.Report(
          source: file.source,
          in_file: in_file(file),
          entries: imported.entries,
          notes: imported.notes,
        )
      report.check(report)
      |> result.replace(report)
      |> result.map_error(Unexplained)
    },
  )
}

fn all(
  tx: pog.Connection,
  file: file.File,
  model: String,
  setting: Setting,
) -> Result(Part, Stopped) {
  // First, so that no link of this import meets an older post.
  use _ <- result.try(
    mattermost_imports.read_from_now(
      tx,
      overlap_ms: setting.hub.chat_overlap_ms,
    )
    |> result.map_error(fn(failure) {
      part.Stopped("chat: " <> string.inspect(failure))
    }),
  )
  use #(known, people_part) <- result.try(people.people_of(tx, file))
  use links <- result.try(people.chat_links(tx, file, known))
  use posts <- result.try(people.handled_posts(tx, file))
  use conversations <- result.try(conversations.run(tx, file, known, model))
  let agent = board.Agent(setting.hub.agent, setting.autonomy)
  use tasks <- result.try(board.run(tx, file, known, agent))
  use skills <- result.map(drafts.run(tx, file, known))
  part.join([
    people_part,
    links,
    posts,
    conversations,
    tasks,
    skills,
    never(file),
  ])
}

/// The records of the sections that are never imported.
fn never(file: file.File) -> Part {
  let entries =
    list.flat_map(file.refused, fn(section) {
      let #(name, count) = section
      list.repeat(
        report.Entry(report.Never(name), "of the file", LeftOut(why(name))),
        count,
      )
    })
  Part(entries, [])
}

fn why(name: String) -> String {
  use <- bool.guard(
    name == "schedules",
    "no work starts at a time because of an import: make them here",
  )
  "no right is taken over: give " <> name <> " here"
}

fn in_file(file: file.File) -> List(#(report.Section, Int)) {
  let messages =
    list.fold(file.conversations, 0, fn(sum, conversation) {
      sum + list.length(conversation.messages)
    })
  let links =
    list.fold(file.tasks, 0, fn(sum, task) { sum + list.length(task.waits_for) })
  list.append(
    [
      #(report.People, list.length(file.people)),
      #(report.ChatLinks, list.length(file.chat_links)),
      #(report.HandledPosts, list.length(file.handled_posts)),
      #(report.Conversations, list.length(file.conversations)),
      #(report.Messages, messages),
      #(report.Tasks, list.length(file.tasks)),
      #(report.TaskLinks, links),
      #(report.Skills, list.length(file.skills)),
    ],
    list.map(file.refused, fn(section) { #(report.Never(section.0), section.1) }),
  )
}

pub fn failure_to_string(failure: Failure) -> String {
  let reason = case failure {
    FileNotRead(path:, reason:) ->
      path <> ": " <> simplifile.describe_error(reason)
    BadFile(file.NotJson) -> "the file is not JSON"
    // How the decoder says that a field is not there.
    BadFile(file.NotAsDocumented(path:, expected: "Field")) ->
      "the file is not as documented: it has no field " <> string.inspect(path)
    BadFile(file.NotAsDocumented(path:, expected:)) ->
      "the file is not as documented, at "
      <> string.inspect(path)
      <> ": expected "
      <> expected
    BadSetting(name:) -> name <> " has an invalid value"
    ModelNotSet -> "KUMONREN_MODEL is not set"
    Broken(part.Stopped(detail:)) -> detail
    UnknownPerson(id:) -> "there is no person " <> string.inspect(id)
    BadExport(reason:) -> "not an export of Hermes: " <> reason
    Unexplained(report.Unexplained(section:, in_file:, accounted:)) ->
      "the report does not add up: "
      <> section
      <> ": "
      <> string.inspect(in_file)
      <> " in the file, "
      <> string.inspect(accounted)
      <> " accounted for"
  }
  "nothing was imported: " <> reason
}
