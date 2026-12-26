//// The conversations of the file that `hermes sessions export` writes: one
//// session on each line. A turn is what the person said and what the agent
//// answered until the person spoke again. Calls of tools and their results are
//// not taken. Pure.

import gleam/bool
import gleam/dynamic/decode.{type Decoder}
import gleam/float
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/time/timestamp.{type Timestamp}
import hub/platform_import/file

/// The one person of an export, as the rest of the import knows them.
pub const owner = "hermes"

/// The line that is not a session, counted from 1.
pub type Problem {
  NotASession(line: Int)
}

type Session {
  Session(id: String, title: Option(String), messages: List(Row))
}

type Row {
  Row(
    id: String,
    role: String,
    text: String,
    at: Float,
    /// Whether the person still sees it: a rewound message they do not.
    seen: Bool,
  )
}

pub fn read(text: String) -> Result(List(file.Conversation), Problem) {
  string.split(text, "\n")
  |> list.index_map(fn(line, index) { #(string.trim(line), index + 1) })
  |> list.filter(fn(line) { line.0 != "" })
  |> list.try_map(fn(line) {
    json.parse(line.0, session())
    |> result.map(conversation)
    |> result.replace_error(NotASession(line.1))
  })
}

fn conversation(session: Session) -> file.Conversation {
  let #(turns, last) =
    list.filter(session.messages, fn(row) { row.seen })
    |> list.fold(#([], None), fn(taken, row) {
      let #(turns, open) = taken
      case row.role, open {
        "user", _ -> #(
          close(turns, open),
          Some(file.Message(row.id, time(row.at), row.text, "")),
        )
        "assistant", Some(turn) -> #(turns, Some(answered(turn, row.text)))
        _, _ -> #(turns, open)
      }
    })
  file.Conversation(
    id: session.id,
    person: owner,
    team: None,
    name: None,
    title: session.title,
    messages: list.reverse(close(turns, last)),
  )
}

fn close(
  turns: List(file.Message),
  open: Option(file.Message),
) -> List(file.Message) {
  case open {
    Some(turn) -> [turn, ..turns]
    None -> turns
  }
}

fn answered(turn: file.Message, more: String) -> file.Message {
  use <- bool.guard(string.trim(more) == "", turn)
  case turn.answer {
    "" -> file.Message(..turn, answer: more)
    said -> file.Message(..turn, answer: said <> "\n\n" <> more)
  }
}

fn time(seconds: Float) -> Timestamp {
  let whole = float.truncate(seconds)
  let nanoseconds = float.round({ seconds -. int.to_float(whole) } *. 1.0e9)
  timestamp.from_unix_seconds_and_nanoseconds(whole, nanoseconds)
}

fn session() -> Decoder(Session) {
  use id <- decode.field("id", decode.string)
  use title <- decode.optional_field(
    "title",
    None,
    decode.optional(decode.string),
  )
  use messages <- decode.field("messages", decode.list(row()))
  decode.success(Session(id:, title:, messages:))
}

fn row() -> Decoder(Row) {
  use id <- decode.field(
    "id",
    decode.one_of(decode.map(decode.int, int.to_string), [decode.string]),
  )
  use role <- decode.field("role", decode.string)
  use text <- decode.optional_field("content", "", content())
  use at <- decode.field(
    "timestamp",
    decode.one_of(decode.float, [decode.map(decode.int, int.to_float)]),
  )
  use active <- decode.optional_field("active", 1, decode.int)
  use compacted <- decode.optional_field("compacted", 0, decode.int)
  use summary <- decode.optional_field(
    "_compressed_summary",
    False,
    decode.bool,
  )
  // A message that compaction put away was said; its summary was not.
  let seen = { active == 1 || compacted == 1 } && !summary
  decode.success(Row(id:, role:, text:, at:, seen:))
}

/// A text, nothing, or parts of which the texts are taken.
fn content() -> Decoder(String) {
  let part = {
    use text <- decode.optional_field("text", "", decode.string)
    decode.success(text)
  }
  decode.one_of(decode.string, [
    decode.list(part)
      |> decode.map(fn(parts) {
        list.filter(parts, fn(text) { text != "" }) |> string.join("\n")
      }),
    decode.optional(decode.string) |> decode.map(option.unwrap(_, "")),
  ])
}
