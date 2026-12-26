//// A skill that the agent offers to the person at the end of work. It is only a
//// call in the history of the turn: nothing reaches the registry until the
//// person keeps it with the usual requests about skills.

import gleam/bool
import gleam/dynamic/decode.{type Decoder}
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import skill_hub

/// What the model reads. A step with this result is shown to the person.
pub const shown = "Shown to your person. Nothing is saved unless they keep it."

const instructions_limit = 20_000

pub type Fields {
  Fields(name: String, description: String, instructions: String)
}

pub type Suggestion {
  Suggestion(name: String, description: String, skill_md: String)
}

/// Why submit and publish would refuse the text, in words for the model.
pub type Refused {
  Refused(reasons: String)
}

/// The fields of the call, as the engine sends them. A missing one is empty, so
/// the check names it.
pub fn decoder() -> Decoder(Fields) {
  use name <- decode.optional_field("name", "", decode.string)
  use description <- decode.optional_field("description", "", decode.string)
  use instructions <- decode.optional_field("instructions", "", decode.string)
  decode.success(Fields(name:, description:, instructions:))
}

/// The skill that the fields make.
pub fn compose(fields: Fields) -> Result(Suggestion, Refused) {
  let Fields(name:, description:, instructions:) = fields
  use <- bool.guard(
    when: string.trim(instructions) == ""
      || string.length(instructions) > instructions_limit,
    return: Error(Refused(
      "instructions must have 1 to "
      <> int.to_string(instructions_limit)
      <> " characters",
    )),
  )
  let skill_md =
    "---\nname: "
    <> name
    <> "\ndescription: "
    <> json.to_string(json.string(description))
    <> "\n---\n"
    <> instructions
    <> "\n"
  case skill_hub.findings(name, [skill_hub.File("SKILL.md", skill_md)]) {
    [] -> Ok(Suggestion(name:, description:, skill_md:))
    findings ->
      list.map(findings, fn(finding) {
        finding.file <> " " <> finding.code <> " " <> finding.detail
      })
      |> string.join("; ")
      |> Refused
      |> Error
  }
}

/// The suggestion in the arguments of a call of `skills`, if it is one.
pub fn of_call(arguments: String) -> Option(Suggestion) {
  let suggest = {
    use action <- decode.field("action", decode.string)
    use fields <- decode.then(decoder())
    case action {
      "suggest" -> decode.success(Some(fields))
      _ -> decode.success(None)
    }
  }
  case json.parse(arguments, suggest) {
    Ok(Some(fields)) -> compose(fields) |> option.from_result
    Ok(None) | Error(_) -> None
  }
}
