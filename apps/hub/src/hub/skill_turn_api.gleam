//// The skills that an agent reads during a turn, for the person of the
//// session. It never writes one; it can only suggest one to the person. The agent of a team reads only what the team
//// and everyone may use: nothing of the person's own.
////
//// An agent that people wrote is no skill, and it reads only those that it
//// names.

import gleam/bool
import gleam/dynamic/decode.{type Decoder}
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option}
import gleam/result
import gleam/string
import hub/agent_powers
import hub/context.{type Context}
import hub/reply
import hub/skill_replies
import hub/skill_suggestion
import hub/skills.{type Stop, Address, Skill}
import hub/turn_access
import hub/written_agent
import registry
import skill_hub
import wisp.{type Request, type Response}

/// The most skills that one list names: more would not fit a tool result.
const list_limit = 100

/// How much of a description a list shows.
const description_limit = 200

type Wanted {
  Lookup(Lookup)
  Suggest(skill_suggestion.Fields)
}

type Lookup {
  Find(words: String)
  Read(scope: String, name: String)
}

/// The route of the `skills` tool. The answer is the text that the model reads.
pub fn call(request: Request, context: Context, turn_id: String) -> Response {
  use _ <- turn_access.require_turn(request, context, turn_id)
  use body <- wisp.require_json(request)
  // The token again: a slow body can outlive it.
  use grant <- turn_access.require_turn(request, context, turn_id)
  use right <- turn_access.require_claim(context, grant)
  case decode.run(body, decoder()) {
    Error(_) -> reply.problem("invalid_body", 422)
    // Nothing is written: the step of the turn is all there is of it.
    Ok(Suggest(fields)) ->
      case skill_suggestion.compose(fields) {
        Ok(_) -> reply.ok(content(skill_suggestion.shown), 200)
        Error(skill_suggestion.Refused(reasons:)) ->
          reply.problem("check_failed: " <> reasons, 422)
      }
    Ok(Lookup(wanted)) ->
      case written_agent.of(context, grant) {
        Ok(agent) -> {
          let named = agent_powers.names_skill(agent)
          act(context, right.person, right.team, named, wanted)
          |> result.map(content)
          |> skill_replies.answer
        }
        Error(written_agent.NotThere) | Error(written_agent.Unknown) ->
          reply.problem("try_again", 503)
      }
  }
}

fn decoder() -> Decoder(Wanted) {
  use action <- decode.field("action", decode.string)
  case action {
    "list" -> {
      use words <- decode.optional_field("words", "", decode.string)
      decode.success(Lookup(Find(words)))
    }
    "read" -> {
      use scope <- decode.field("scope", decode.string)
      use name <- decode.field("name", decode.string)
      decode.success(Lookup(Read(scope, name)))
    }
    "suggest" -> skill_suggestion.decoder() |> decode.map(Suggest)
    _ -> decode.failure(Lookup(Find("")), "action")
  }
}

/// Some skills are kept out by `named`, which gets the scope and the name.
fn act(
  context: Context,
  owner: String,
  team: Option(String),
  named: fn(String, String) -> Bool,
  wanted: Lookup,
) -> Result(String, Stop) {
  case wanted {
    Find(words) -> {
      use scopes <- result.try(skills.working(context, owner, team))
      let store = skill_hub.postgres(context.db)
      skill_hub.find_skills(store, scopes:, label: skills.in_use, words:)
      |> result.map(fn(found) {
        list.filter(found, fn(skill) {
          !skill.agent
          && skills.vouched(skill.scope, owner, team)
          && named(skill.scope, skill.name)
        })
        |> listed
      })
      |> result.map_error(Skill)
    }
    Read(scope, name) -> {
      let absent = Error(Skill(skill_hub.Refused(registry.NotFound)))
      use <- bool.guard(when: !named(scope, name), return: absent)
      use skill <- result.try(skills.read_working(
        context,
        owner,
        team,
        Address(scope, name),
      ))
      case skill.agent {
        True -> absent
        False -> Ok(shown(skill))
      }
    }
  }
}

fn listed(found: List(skill_hub.Found)) -> String {
  case list.split(found, list_limit) {
    #([], _) -> "no skill found"
    #(first, rest) -> {
      let lines = list.map(first, line) |> string.join("\n")
      case rest {
        [] -> lines
        _ -> lines <> "\nmore skills: narrow the list with words"
      }
    }
  }
}

/// One skill in one line of bounded size, whatever its description holds.
fn line(skill: skill_hub.Found) -> String {
  let description =
    skill.description
    |> string.replace("\r\n", " ")
    |> string.replace("\r", " ")
    |> string.replace("\n", " ")
    |> string.to_utf_codepoints
    |> list.take(description_limit)
    |> string.from_utf_codepoints
  skill.scope <> " " <> skill.name <> ": " <> description
}

fn shown(skill: skill_hub.Skill) -> String {
  let files =
    list.map(skill.files, fn(file) {
      "\n\n--- " <> file.path <> " ---\n" <> file.text
    })
    |> string.concat
  skill.name <> ", version " <> int.to_string(skill.version) <> files
}

fn content(text: String) -> List(#(String, Json)) {
  [#("content", json.string(text))]
}
