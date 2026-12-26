//// The check of a skill or an agent before it is published. Pure, and the same
//// for every text: whoever sent it, the answer depends only on the files.
////
//// Both are data. Only text formats are allowed, nothing in them is ever run,
//// and no field gives a right: an agent names what it uses, and the rights of
//// the person who talks to it decide what it gets.

import gleam/bool
import gleam/dict
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import skill_hub/agent
import skill_hub/bundle
import skill_hub/domain.{
  type Agent, type Card, type File, type Finding, type Offered, type Problem,
  BadPath, BesideAgent, EmptyFile, Finding, FormatNotAllowed, HiddenCharacter,
  ImageUnknown, NoInstructions, NotASkill, OtherName, PathTaken, Script,
  SizeUnknown, TooManyFiles,
}
import skill_hub/front_matter

const instructions = "SKILL.md"

const agent_file = "AGENT.md"

const file_limit = 100

const path_limit = 200

const path_characters =
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"

/// A list of what is allowed, not of what is dangerous: nobody can name every
/// format that some program would run.
pub const formats = [
  "md",
  "txt",
  "csv",
  "tsv",
  "json",
  "yaml",
  "yml",
  "toml",
  "xml",
]

/// The files of a stored version. A text that is not a skill has no files.
pub fn files(text: String) -> List(File) {
  bundle.decode(text) |> result.unwrap([])
}

/// The agent in the files of a version that passed the check, unless it is a
/// skill.
pub fn agent_of(files: List(File)) -> Option(Agent) {
  case files {
    [file] if file.path == agent_file ->
      agent.read(file.text)
      |> result.map(fn(found) { found.1 })
      |> option.from_result
    _ -> None
  }
}

/// `name` is the name of the record. An agent may name only an image and a
/// size that are `offered`.
pub fn text(
  name: String,
  text: String,
  offered: Offered,
) -> Result(Card, List(Finding)) {
  case bundle.decode(text) {
    Ok(files) -> {
      let unknown = not_offered(files, offered)
      case all(name, files), unknown {
        Ok(card), [] -> Ok(card)
        Ok(_), _ -> Error(unknown)
        Error(findings), _ -> Error(list.append(findings, unknown))
      }
    }
    Error(bundle.NotABundle(_)) | Error(bundle.OtherFormat(_)) ->
      Error([Finding("", NotASkill)])
  }
}

/// The findings in files that are not stored. An agent in them would find no
/// image and no size.
pub fn unstored(name: String, files: List(File)) -> List(Finding) {
  case text(name, bundle.encode(files), domain.Offered([], [])) {
    Ok(_) -> []
    Error(findings) -> findings
  }
}

/// Nothing for a skill, or for a file that is no agent for another reason.
fn not_offered(files: List(File), offered: Offered) -> List(Finding) {
  case agent_of(files) {
    None -> []
    Some(agent) -> {
      let unknown = fn(name, known, problem) {
        case name {
          Some(name) ->
            case list.contains(known, name) {
              True -> []
              False -> [Finding(agent_file, problem(name))]
            }
          None -> []
        }
      }
      list.append(
        unknown(agent.image, offered.images, ImageUnknown),
        unknown(agent.size, offered.sizes, SizeUnknown),
      )
    }
  }
}

fn all(name: String, files: List(File)) -> Result(Card, List(Finding)) {
  // Nothing else is looked at in a heap of files.
  use <- bool.guard(
    when: list.length(files) > file_limit,
    return: Error([Finding("", TooManyFiles(file_limit))]),
  )
  let findings = list.append(taken(files), list.flat_map(files, file))
  case card(name, files), findings {
    Ok(card), [] -> Ok(card)
    Ok(_), findings -> Error(findings)
    Error(problems), findings -> Error(list.append(problems, findings))
  }
}

/// `SKILL.md` makes a skill. Without it `AGENT.md` makes an agent.
fn card(name: String, files: List(File)) -> Result(Card, List(Finding)) {
  let at = fn(path) { list.find(files, fn(file) { file.path == path }) }
  case at(instructions), at(agent_file) {
    Error(Nil), Error(Nil) -> Error([Finding(instructions, NoInstructions)])
    Ok(file), _ -> front_matter.read(file.text) |> named(name, instructions)
    Error(Nil), Ok(file) -> {
      let beside =
        list.filter(files, fn(other) { other.path != agent_file })
        |> list.map(fn(other) { Finding(other.path, BesideAgent) })
      let card =
        agent.read(file.text)
        |> result.map(fn(found) { found.0 })
        |> named(name, agent_file)
      case card, beside {
        Ok(card), [] -> Ok(card)
        Ok(_), _ -> Error(beside)
        Error(findings), _ -> Error(list.append(findings, beside))
      }
    }
  }
}

fn named(
  read: Result(Card, List(Problem)),
  name: String,
  path: String,
) -> Result(Card, List(Finding)) {
  case read {
    Ok(card) if card.name == name -> Ok(card)
    Ok(card) -> Error([Finding(path, OtherName(card.name))])
    Error(problems) -> Error(list.map(problems, Finding(path, _)))
  }
}

fn taken(files: List(File)) -> List(Finding) {
  files
  |> list.group(fn(file) { string.lowercase(file.path) })
  |> dict.values
  |> list.filter_map(fn(same) {
    case same {
      [file, _, ..] -> Ok(Finding(file.path, PathTaken))
      _ -> Error(Nil)
    }
  })
  |> list.sort(fn(a, b) { string.compare(a.file, b.file) })
}

fn file(file: File) -> List(Finding) {
  list.map(problems(file), Finding(file.path, _))
}

/// What is wrong with one file, whatever else there is.
pub fn problems(file: File) -> List(Problem) {
  [path(file.path), format(file.path), content(file.text)]
  |> list.filter_map(fn(checked) {
    case checked {
      Ok(Nil) -> Error(Nil)
      Error(problem) -> Ok(problem)
    }
  })
}

fn path(path: String) -> Result(Nil, Problem) {
  let parts = string.split(path, "/")
  let directories = list.take(parts, list.length(parts) - 1)
  let good =
    string.length(path) <= path_limit
    && list.all(parts, fn(part) {
      part != ""
      && !string.starts_with(part, ".")
      && list.all(string.to_graphemes(part), string.contains(path_characters, _))
    })
    // A file has a dot, so no file can stand where a directory is needed.
    && !list.any(directories, string.contains(_, "."))
  case good {
    True -> Ok(Nil)
    False -> Error(BadPath)
  }
}

fn format(path: String) -> Result(Nil, Problem) {
  let ending = case list.reverse(string.split(path, ".")) {
    [ending, _, ..] -> string.lowercase(ending)
    _ -> ""
  }
  case list.contains(formats, ending) {
    True -> Ok(Nil)
    False -> Error(FormatNotAllowed)
  }
}

fn content(text: String) -> Result(Nil, Problem) {
  use <- bool.guard(when: string.trim(text) == "", return: Error(EmptyFile))
  use <- bool.guard(when: string.starts_with(text, "#!"), return: Error(Script))
  case domain.hidden_character(text) {
    Some(code) -> Error(HiddenCharacter(code))
    None -> Ok(Nil)
  }
}
