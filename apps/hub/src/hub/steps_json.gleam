//// The steps and the models of a turn for the public API.

import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import hub/skill_suggestion
import hub/steps.{type Step, type Trace}

const shown_characters = 500

fn cut(text: String) -> String {
  let length = string.length(text)
  case length > shown_characters {
    False -> text
    True ->
      string.slice(text, 0, shown_characters)
      <> "… (cut: "
      <> int.to_string(shown_characters)
      <> " of "
      <> int.to_string(length)
      <> " characters shown)"
  }
}

pub fn fields(trace: Trace) -> List(#(String, Json)) {
  [
    #("models", json.array(trace.models, json.string)),
    #("steps", json.array(trace.steps, step)),
  ]
}

fn step(step: Step) -> Json {
  let fields = case step {
    steps.ModelCall(outcome) -> model_call(outcome)
    steps.ToolCall(name:, arguments:, outcome:) -> {
      let suggested = suggestion(name, arguments, outcome)
      let #(outcome, result) = tool_outcome(outcome)
      let fields = [
        #("kind", json.string("tool_call")),
        #("name", json.string(cut(name))),
        #("arguments", json.string(cut(arguments))),
        #("outcome", json.string(outcome)),
        #("result", json.nullable(result, json.string)),
      ]
      list.append(fields, suggested)
    }
    steps.DocumentRead(name:) -> [
      #("kind", json.string("document_read")),
      #("name", json.string(cut(name))),
    ]
    steps.Approval(kind:, tool:, person:) -> [
      #("kind", json.string("approval")),
      #("event", json.string(approval(kind))),
      #("tool", json.string(cut(tool))),
      #("person", json.nullable(person, json.string)),
    ]
  }
  json.object(fields)
}

/// The skill that the step offers to the person, whole: what they keep is this
/// text, so it is not cut like the arguments.
fn suggestion(
  name: String,
  arguments: String,
  outcome: steps.ToolOutcome,
) -> List(#(String, Json)) {
  case name, outcome {
    "skills", steps.Returned(content:) if content == skill_suggestion.shown ->
      case skill_suggestion.of_call(arguments) {
        Some(found) -> [
          #(
            "suggestion",
            json.object([
              #("name", json.string(found.name)),
              #("description", json.string(found.description)),
              #("skill_md", json.string(found.skill_md)),
            ]),
          ),
        ]
        None -> []
      }
    _, steps.Returned(..)
    | _, steps.StartedNoResult
    | _, steps.NoResultYet
    | _, steps.Held
    | _, steps.OutcomeUnknown
    | _, steps.NoResult
    -> []
  }
}

/// The model that answered, or the one that was asked.
fn model_call(outcome: steps.ModelOutcome) -> List(#(String, Json)) {
  let #(model, outcome) = case outcome {
    steps.Answered(model:) -> #(model, "answered")
    steps.NoAnswerYet(asked:) -> #(asked, "not_yet")
    steps.AnswerUnknown(asked:) -> #(asked, "unknown")
    steps.NotSent(asked:) -> #(asked, "not_sent")
  }
  [
    #("kind", json.string("model_call")),
    #("model", json.string(model)),
    #("outcome", json.string(outcome)),
  ]
}

fn tool_outcome(outcome: steps.ToolOutcome) -> #(String, Option(String)) {
  case outcome {
    steps.Returned(content:) -> #("returned", Some(cut(content)))
    steps.StartedNoResult -> #("started", None)
    steps.NoResultYet -> #("not_yet", None)
    steps.Held -> #("held", None)
    steps.OutcomeUnknown -> #("unknown", None)
    steps.NoResult -> #("none", None)
  }
}

fn approval(kind: steps.ApprovalKind) -> String {
  case kind {
    steps.Asked -> "asked"
    steps.Approved -> "approved"
    steps.Denied -> "denied"
    steps.Used -> "used"
    steps.Cancelled -> "cancelled"
  }
}
