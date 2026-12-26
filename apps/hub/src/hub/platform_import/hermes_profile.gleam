//// What is taken from the archive of a profile of Hermes: the skills that the
//// person or their agent made, and what the agent remembers. The skills that
//// come with Hermes, its settings, keys and scheduled jobs are left. Pure.

import gleam/bit_array
import gleam/list
import gleam/option.{type Option, None}
import gleam/result
import gleam/set.{type Set}
import gleam/string
import skill_hub

/// A skill of the profile: the files of its directory, with paths inside of it.
pub type Skill {
  Skill(directory: String, entries: List(skill_hub.Entry))
}

pub type Profile {
  Profile(
    skills: List(Skill),
    /// How many skills of Hermes itself were left.
    bundled: Int,
    /// What the agent noted and what it knows of the person, one each.
    memory: List(String),
    /// Files that are there and are not taken.
    left: List(String),
  )
}

/// Between two entries of a memory file of Hermes.
const delimiter = "\n§\n"

/// The paths of an archive of `hermes profile export` begin with the name of the
/// profile. One that a person packed themselves may begin with `skills`.
pub fn read(files: List(#(String, BitArray))) -> Profile {
  let files = list.map(files, fn(file) { #(inside(file.0), file.1) })
  let text = fn(wanted) {
    list.key_find(files, wanted)
    |> result.try(bit_array.to_string)
    |> result.unwrap("")
  }
  let bundled = manifest(text("skills/.bundled_manifest"))
  let roots =
    list.filter_map(files, fn(file) {
      case string.split(file.0, "/") {
        ["skills", ..rest] ->
          case list.reverse(rest) {
            ["SKILL.md", ..parents] -> Ok(list.reverse(parents))
            _ -> Error(Nil)
          }
        _ -> Error(Nil)
      }
    })
    // Hidden directories hold the archive and the hub of skills.
    |> list.filter(fn(root) {
      root != [] && !list.any(root, string.starts_with(_, "."))
    })
  let #(taken, left_bundled) =
    list.partition(roots, fn(root) {
      let directory = "skills/" <> string.join(root, "/")
      let name =
        front_name(text(directory <> "/SKILL.md"))
        |> option.lazy_unwrap(fn() {
          list.last(root) |> result.unwrap(directory)
        })
      !set.contains(bundled, name)
    })
  let skills =
    list.map(taken, fn(root) {
      let directory = "skills/" <> string.join(root, "/")
      let own =
        list.filter_map(files, fn(file) {
          case string.starts_with(file.0, directory <> "/") {
            True -> Ok(skill_hub.file_entry(file.0, file.1))
            False -> Error(Nil)
          }
        })
      Skill(directory:, entries: own)
    })
  let memory =
    ["memories/USER.md", "memories/MEMORY.md"]
    |> list.flat_map(fn(path) {
      string.replace(text(path), "\r\n", "\n") |> string.split(delimiter)
    })
    |> list.map(string.trim)
    |> list.filter(fn(entry) { entry != "" })
    |> list.unique
  let left =
    ["SOUL.md", "cron/jobs.json", "config.yaml"]
    |> list.filter(fn(wanted) { list.key_find(files, wanted) != Error(Nil) })
  Profile(skills:, bundled: list.length(left_bundled), memory:, left:)
}

const parts = ["skills", "memories", "cron", "SOUL.md", "config.yaml"]

/// The path without the name of the profile.
fn inside(path: String) -> String {
  let path = case path {
    "./" <> rest -> rest
    _ -> path
  }
  case string.split_once(path, "/") {
    Ok(#(first, rest)) ->
      case list.contains(parts, first) {
        True -> path
        False -> rest
      }
    Error(Nil) -> path
  }
}

/// `.bundled_manifest` has a line `name:hash` for each skill of Hermes.
fn manifest(text: String) -> Set(String) {
  string.split(text, "\n")
  |> list.map(fn(line) {
    let line = string.trim(line)
    case string.split_once(line, ":") {
      Ok(#(name, _)) -> name
      Error(Nil) -> line
    }
  })
  |> list.filter(fn(name) { name != "" })
  |> set.from_list
}

/// The `name` of the front matter.
fn front_name(text: String) -> Option(String) {
  case string.split(string.replace(text, "\r\n", "\n"), "\n") {
    ["---", ..lines] ->
      list.take_while(lines, fn(line) { line != "---" })
      |> list.find_map(fn(line) {
        case line {
          "name:" <> name -> Ok(string.trim(name))
          _ -> Error(Nil)
        }
      })
      |> option.from_result
    _ -> None
  }
}
