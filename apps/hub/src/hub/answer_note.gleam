//// What the hub adds to the stored answer of a turn: questions that nobody
//// answered (ADR-0062) and how its plans ended (ADR-0070). It writes this itself,
//// so no model can leave it out.

import approvals
import audit
import gleam/dict
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import hub/answer
import hub/context.{type Context}
import hub/held_call
import hub/mcp/free_call
import hub/model_receipt
import hub/model_setting
import hub/question_api
import hub/reply
import hub/send_record
import mcp_plans
import pog
import questions
import sessions
import wisp.{type Response}

/// The lines to add. Nothing changes them once the turn has ended, so a repeat and
/// a replay get the same ones.
pub fn lines(
  db: pog.Connection,
  turn_id: String,
) -> Result(List(String), Response) {
  use lapses <- result.try(
    questions.lapsed(db, turn_id) |> result.map_error(question_api.failed),
  )
  use ends <- result.try(
    mcp_plans.plan_ends(db, turn_id) |> result.map_error(free_call.refused),
  )
  // Of a plan that asked nobody the person knows nothing.
  use allowed <- result.map(
    list.try_map(ends, fn(end) {
      approvals.find_question(db, send_record.request_id(turn_id, end.0))
      |> result.map(fn(question) {
        case question {
          Some(question) if question.state == approvals.Used -> [end.1]
          _ -> []
        }
      })
    })
    |> result.map_error(fn(refusal) {
      held_call.failed(held_call.Stored(refusal))
    }),
  )
  list.append(list.map(lapses, lapse), list.flatten(allowed))
}

pub fn disclosure(
  context: Context,
  turn: String,
  primary: String,
) -> Result(List(String), Response) {
  case model_setting.spare_for(context.additional_models, primary) {
    None -> Ok([])
    Some(_) -> {
      use events <- result.try(
        audit.events(context.db, turn)
        |> result.map_error(fn(_) {
          reply.problem("model_receipt_unavailable", 503)
        }),
      )
      model_receipt.note(events, turn)
      |> result.map_error(fn(_) { reply.defect("missing model reservation") })
    }
  }
}

/// Checked personal answers and comparisons are always objects. Only the
/// hub can write this envelope: the checked original followed by the lines
/// for the person. Neither replay nor context has to edit answer text.
pub fn store(
  original: String,
  model: List(String),
  notes: List(String),
) -> String {
  case model {
    [] -> add(original, notes)
    _ ->
      json.array([original, ..list.append(model, notes)], json.string)
      |> json.to_string
  }
}

fn read(stored: String) -> #(String, List(String)) {
  case stored {
    "[" <> _ ->
      case json.parse(stored, decode.list(decode.string)) {
        Ok([original, line, ..rest]) -> #(original, [line, ..rest])
        Ok(_) | Error(_) -> #(stored, [])
      }
    _ -> #(stored, [])
  }
}

pub fn present(stored: String) -> String {
  let #(original, lines) = read(stored)
  add(original, lines)
}

pub fn original(stored: String) -> String {
  read(stored).0
}

fn lapse(lapse: questions.Lapse) -> String {
  "No answer to \""
  <> string.replace(lapse.text, "\n", " ")
  <> "\" came in time, so I went on with: "
  <> lapse.fallback
  <> "."
}

/// The stored answer with these lines. A personal answer starts with them, so that
/// a cut of a long answer keeps them. Another answer gets the field `note`.
pub fn add(stored: String, lines: List(String)) -> String {
  case lines {
    [] -> stored
    _ -> {
      let note = string.join(lines, "\n")
      case answer.personal(stored) {
        Ok(text) -> personal(note <> "\n\n" <> text)
        Error(_) -> set(stored, dict.insert(_, "note", json.string(note)))
      }
    }
  }
}

/// The answer as the engine gave it, for a replay of its turn.
pub fn remove(stored: String, lines: List(String)) -> String {
  case lines {
    [] -> stored
    _ ->
      case answer.personal(stored) {
        Ok(text) -> {
          let prefix = string.join(lines, "\n") <> "\n\n"
          case string.starts_with(text, prefix) {
            True -> personal(string.drop_start(text, string.length(prefix)))
            False -> stored
          }
        }
        Error(_) -> set(stored, dict.delete(_, "note"))
      }
  }
}

/// The end of a turn as its engine gave it: a replay compares with this.
pub fn as_the_engine_ended(
  state: sessions.State,
  lines: List(String),
) -> sessions.State {
  case state {
    sessions.Done(answer:, private_draft:) -> {
      let checked = case read(answer) {
        #(body, []) -> remove(body, lines)
        #(body, [_, ..]) -> body
      }
      sessions.Done(checked, private_draft)
    }
    sessions.Running
    | sessions.Waiting
    | sessions.Stopping
    | sessions.Stopped
    | sessions.Failed(_) -> state
  }
}

fn personal(text: String) -> String {
  json.object([#("text", json.string(text))]) |> json.to_string
}

/// Changes a field of an answer object. The keys stay sorted, as
/// `answer.normalize` writes them.
fn set(
  stored: String,
  change: fn(dict.Dict(String, json.Json)) -> dict.Dict(String, json.Json),
) -> String {
  json.parse(stored, answer.fields_decoder())
  |> result.map(fn(fields) { answer.object(change(fields)) |> json.to_string })
  |> result.unwrap(stored)
}
