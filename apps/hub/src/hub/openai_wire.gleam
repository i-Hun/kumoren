//// What a client of the OpenAI chat completions API sends and gets back, as far
//// as the hub speaks it (ADR-0117). Pure.

import gleam/bool
import gleam/dict
import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

/// The longest text of one message that a conversation takes.
const text_limit = 32_000

const left_out = "(Earlier messages of the program were left out.)"

/// Room for the lines around the messages.
const spare = 500

pub type Message {
  Message(role: String, content: String)
}

pub type Request {
  Request(model: String, messages: List(Message), stream: Bool)
}

/// What the client asks of the API and the hub does not do.
pub type Wrong {
  NotAsked(why: String)
}

pub fn read(body: String) -> Result(Request, Wrong) {
  case json.parse(body, decoder()) {
    Error(_) ->
      Error(NotAsked(
        "expected `model` and `messages`, each message with a `role` and a `content` of text",
      ))
    Ok(#(_, tools, _)) if tools > 0 ->
      Error(NotAsked(
        "`tools` and `functions` are not taken: the agent uses its own tools",
      ))
    Ok(#(_, _, choices)) if choices > 1 ->
      Error(NotAsked("`n` above 1 is not taken"))
    Ok(#(request, _, _)) ->
      case list.last(request.messages) |> result.map(fn(last) { last.role }) {
        Ok("user") -> Ok(request)
        Ok(_) | Error(Nil) ->
          Error(NotAsked("the last message must have the role `user`"))
      }
  }
}

/// The request, how many tools it names and how many choices it asks for.
fn decoder() -> Decoder(#(Request, Int, Int)) {
  use model <- decode.field("model", decode.string)
  use messages <- decode.field("messages", decode.list(message()))
  use stream <- optional("stream", False, decode.bool)
  use tools <- optional("tools", 0, count())
  use functions <- optional("functions", 0, count())
  use choices <- optional("n", 1, decode.int)
  decode.success(#(
    Request(model:, messages:, stream:),
    tools + functions,
    choices,
  ))
}

/// A field that may be missing or `null`.
fn optional(
  name: String,
  default: value,
  decoder: Decoder(value),
  next: fn(value) -> Decoder(final),
) -> Decoder(final) {
  let nullable =
    decode.optional(decoder) |> decode.map(option.unwrap(_, default))
  decode.optional_field(name, default, nullable, next)
}

fn count() -> Decoder(Int) {
  decode.list(decode.dynamic) |> decode.map(list.length)
}

fn message() -> Decoder(Message) {
  use role <- decode.field("role", decode.string)
  use content <- decode.field("content", content())
  decode.success(Message(role:, content:))
}

/// A text, or a list of parts that are all text.
fn content() -> Decoder(String) {
  let part = {
    use kind <- decode.field("type", decode.string)
    case kind {
      "text" -> decode.at(["text"], decode.string)
      _ -> decode.failure("", "a part of text")
    }
  }
  decode.one_of(decode.string, [
    decode.list(part) |> decode.map(string.join(_, "\n")),
  ])
}

/// The one message of the conversation that stands for the request. A new
/// conversation gets all that the program said; one that goes on knows it
/// already, and gets the instructions of the program and the last message.
pub fn text(messages: List(Message), goes_on: Bool) -> String {
  let #(instructions, said) =
    list.partition(messages, fn(message) {
      message.role == "system" || message.role == "developer"
    })
  let said = case goes_on {
    True -> list.reverse(said) |> list.take(1)
    False -> said
  }
  case instructions, said {
    [], [only] -> only.content
    _, _ -> {
      let head = list.map(instructions, block)
      let room =
        text_limit - spare - { string.join(head, "\n\n") |> string.length }
      let #(kept, whole) = newest(list.reverse(said), room, [])
      let note = case whole {
        True -> []
        False -> [left_out]
      }
      [
        ["A program sent this conversation. Answer its last message."],
        head,
        note,
        list.map(kept, block),
      ]
      |> list.flatten
      |> string.join("\n\n")
    }
  }
}

fn block(message: Message) -> String {
  "## " <> message.role <> "\n" <> message.content
}

/// The newest messages that fit, in their order, and whether these are all. The
/// last one is kept in any case: the conversation says if it is too long.
fn newest(
  latest_first: List(Message),
  room: Int,
  kept: List(Message),
) -> #(List(Message), Bool) {
  case latest_first {
    [] -> #(kept, True)
    [message, ..earlier] -> {
      let room = room - string.length(block(message)) - 2
      use <- bool.guard(room < 0 && kept != [], #(kept, False))
      newest(earlier, room, [message, ..kept])
    }
  }
}

/// The text of a finished answer. The personal agent keeps its answer as a text
/// in a JSON object of its own; another shape stays as it is.
pub fn readable(answer: String) -> String {
  let only_text = {
    use fields <- result.try(
      json.parse(answer, decode.dict(decode.string, decode.dynamic))
      |> result.replace_error(Nil),
    )
    case dict.to_list(fields) {
      [#("text", value)] ->
        decode.run(value, decode.string) |> result.replace_error(Nil)
      _ -> Error(Nil)
    }
  }
  result.unwrap(only_text, answer)
}

/// What names one completion.
pub type Completion {
  Completion(id: String, model: String, created: Int)
}

/// The first chunk of a stream says who speaks.
pub fn opening(completion: Completion) -> String {
  chunk(
    completion,
    [#("role", json.string("assistant")), #("content", json.string(""))],
    None,
  )
}

pub fn delta(completion: Completion, text: String) -> String {
  chunk(completion, [#("content", json.string(text))], None)
}

pub fn closing(completion: Completion) -> String {
  chunk(completion, [], Some("stop"))
}

fn chunk(
  completion: Completion,
  delta: List(#(String, Json)),
  finish: Option(String),
) -> String {
  envelope(completion, "chat.completion.chunk", [
    #("index", json.int(0)),
    #("delta", json.object(delta)),
    #("finish_reason", json.nullable(finish, json.string)),
  ])
}

/// The whole answer of a request without a stream.
pub fn whole(completion: Completion, text: String) -> String {
  envelope(completion, "chat.completion", [
    #("index", json.int(0)),
    #(
      "message",
      json.object([
        #("role", json.string("assistant")),
        #("content", json.string(text)),
      ]),
    ),
    #("finish_reason", json.string("stop")),
  ])
}

fn envelope(
  completion: Completion,
  object: String,
  choice: List(#(String, Json)),
) -> String {
  json.object([
    #("id", json.string(completion.id)),
    #("object", json.string(object)),
    #("created", json.int(completion.created)),
    #("model", json.string(completion.model)),
    #("choices", json.preprocessed_array([json.object(choice)])),
  ])
  |> json.to_string
}

pub fn models(names: List(String)) -> String {
  let model = fn(name) {
    json.object([
      #("id", json.string(name)),
      #("object", json.string("model")),
      #("created", json.int(0)),
      #("owned_by", json.string("kumonren")),
    ])
  }
  json.object([
    #("object", json.string("list")),
    #("data", json.array(names, model)),
  ])
  |> json.to_string
}

/// The shape of an error of the API.
pub fn error(status: Int, code: String, message: String) -> String {
  let kind = case status {
    401 -> "authentication_error"
    403 -> "permission_error"
    429 -> "rate_limit_error"
    _ if status >= 500 -> "server_error"
    _ -> "invalid_request_error"
  }
  json.object([
    #(
      "error",
      json.object([
        #("message", json.string(message)),
        #("type", json.string(kind)),
        #("code", json.string(code)),
      ]),
    ),
  ])
  |> json.to_string
}

/// The note that ends an answer which will not come here.
pub fn waits(conversation: String) -> String {
  "[Kumonren] The agent waits for a person: an approval or an answer. Open the conversation "
  <> conversation
  <> " in Kumonren. Nothing more comes here."
}

pub const stopped = "[Kumonren] The work was stopped."

/// The id of a completion names its turn.
pub fn completion_id(turn_id: String) -> String {
  "chatcmpl-" <> turn_id
}

/// A name of a conversation as the public API takes it.
pub fn is_name(name: String) -> Bool {
  let allowed =
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
  name != ""
  && string.length(name) <= 64
  && list.all(string.to_graphemes(name), string.contains(allowed, _))
}
