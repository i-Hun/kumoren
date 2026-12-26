//// What the file has, what was moved and what was left out and why. An import
//// whose report does not add up is not kept.

import gleam/int
import gleam/list
import gleam/string

pub type Section {
  People
  Conversations
  Messages
  ChatLinks
  HandledPosts
  Tasks
  TaskLinks
  Skills
  MemoryRecords
  /// A section of the file that is never imported.
  Never(name: String)
}

/// What became of one record.
pub type Fate {
  Moved
  /// An earlier import or somebody here made it.
  Present
  LeftOut(reason: String)
}

/// `record` names it as the file does.
pub type Entry {
  Entry(section: Section, record: String, fate: Fate)
}

pub type Report {
  Report(
    source: String,
    /// How many records the file has in each section.
    in_file: List(#(Section, Int)),
    entries: List(Entry),
    /// What was moved in another shape, or needs a person.
    notes: List(String),
  )
}

/// A section whose records are not all accounted for.
pub type Unexplained {
  Unexplained(section: String, in_file: Int, accounted: Int)
}

/// Every record of the file has one fate, and no other record has one.
pub fn check(report: Report) -> Result(Nil, Unexplained) {
  let sections =
    list.append(
      list.map(report.in_file, fn(count) { count.0 }),
      list.map(report.entries, fn(entry) { entry.section }),
    )
    |> list.unique
  list.try_each(sections, fn(section) {
    let in_file =
      list.filter(report.in_file, fn(count) { count.0 == section })
      |> list.fold(0, fn(sum, count) { sum + count.1 })
    let accounted = list.length(of(report, section))
    case in_file == accounted {
      True -> Ok(Nil)
      False -> Error(Unexplained(name(section), in_file, accounted))
    }
  })
}

fn of(report: Report, section: Section) -> List(Entry) {
  list.filter(report.entries, fn(entry) { entry.section == section })
}

pub fn name(section: Section) -> String {
  case section {
    People -> "people"
    Conversations -> "conversations"
    Messages -> "messages"
    ChatLinks -> "chat links"
    HandledPosts -> "handled posts"
    Tasks -> "tasks"
    TaskLinks -> "task links"
    Skills -> "skills"
    MemoryRecords -> "memory records"
    Never(name:) -> name
  }
}

/// For the terminal. Names of the file are quoted where they are put into
/// `record`, so none can steer it.
pub fn to_string(report: Report) -> String {
  let counts =
    list.map(report.in_file, fn(count) {
      let #(section, in_file) = count
      let entries = of(report, section)
      let how_many = fn(wanted) { list.count(entries, wanted) |> int.to_string }
      name(section)
      <> ": "
      <> int.to_string(in_file)
      <> " in the file, "
      <> how_many(fn(entry) { entry.fate == Moved })
      <> " moved, "
      <> how_many(fn(entry) { entry.fate == Present })
      <> " already here, "
      <> how_many(fn(entry) {
        case entry.fate {
          LeftOut(_) -> True
          Moved | Present -> False
        }
      })
      <> " left out"
    })
  let left_out =
    list.filter_map(report.entries, fn(entry) {
      case entry.fate {
        LeftOut(reason:) ->
          Ok(
            "  " <> name(entry.section) <> " " <> entry.record <> ": " <> reason,
          )
        Moved | Present -> Error(Nil)
      }
    })
    // A section that is never imported gives the same line for every record.
    |> list.unique
  [
    ["Imported from " <> string.inspect(report.source) <> "."],
    counts,
    titled("Left out:", left_out),
    titled("Notes:", list.map(report.notes, fn(note) { "  " <> note })),
  ]
  |> list.flatten
  |> string.join("\n")
}

fn titled(title: String, lines: List(String)) -> List(String) {
  case lines {
    [] -> []
    [_, ..] -> [title, ..lines]
  }
}
