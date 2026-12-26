//// The lines of the Agent Client Protocol (version 1), as far as the client
//// speaks it: JSON-RPC, one message a line. Pure.

import gleam/bool
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

pub const version = 1

/// What the editor wrote. An id goes back as it came.
pub type Incoming {
  Asked(id: Json, method: String, params: Dynamic)
  Told(method: String, params: Dynamic)
  /// The answer to a request of ours, by its number.
  Answered(id: Int, result: Dynamic)
  Unreadable
}

pub fn read(line: String) -> Incoming {
  let id =
    decode.one_of(decode.map(decode.string, json.string), [
      decode.map(decode.int, json.int),
    ])
  let decoder = {
    use asked <- decode.optional_field("id", None, decode.map(id, Some))
    use method <- decode.optional_field(
      "method",
      None,
      decode.map(decode.string, Some),
    )
    use params <- decode.optional_field(
      "params",
      dynamic.properties([]),
      decode.dynamic,
    )
    case asked, method {
      Some(id), Some(method) -> decode.success(Asked(id, method, params))
      None, Some(method) -> decode.success(Told(method, params))
      _, None -> {
        use number <- decode.field("id", decode.int)
        use result <- decode.optional_field(
          "result",
          dynamic.nil(),
          decode.dynamic,
        )
        decode.success(Answered(number, result))
      }
    }
  }
  json.parse(line, decoder) |> result.unwrap(Unreadable)
}

/// The option that the editor chose for a request of permission. `None`: it
/// gave the request up.
pub fn chosen(result: Dynamic) -> Option(String) {
  decode.run(result, decode.at(["outcome", "optionId"], decode.string))
  |> option.from_result
}

/// The session that the parameters name.
pub fn session(params: Dynamic) -> Option(String) {
  decode.run(params, decode.at(["sessionId"], decode.string))
  |> option.from_result
}

/// Why a prompt is not taken.
pub type Wrong {
  NotText
  Empty
}

/// The one text of the blocks of a prompt.
pub fn prompt(params: Dynamic) -> Result(String, Wrong) {
  use blocks <- result.try(
    decode.run(params, decode.at(["prompt"], decode.list(block())))
    |> result.replace_error(NotText),
  )
  let text = string.join(blocks, "\n\n")
  use <- bool.guard(string.trim(text) == "", Error(Empty))
  Ok(text)
}

/// A text, a file that the editor sends along, or a link.
fn block() -> Decoder(String) {
  use kind <- decode.field("type", decode.string)
  case kind {
    "text" -> decode.at(["text"], decode.string)
    "resource" -> {
      use uri <- decode.subfield(["resource", "uri"], decode.string)
      use text <- decode.subfield(["resource", "text"], decode.string)
      decode.success("File " <> uri <> ":\n```\n" <> text <> "\n```")
    }
    "resource_link" -> {
      use name <- decode.field("name", decode.string)
      use uri <- decode.field("uri", decode.string)
      decode.success("Link: " <> name <> " " <> uri)
    }
    _ -> decode.failure("", "a block of text")
  }
}

pub fn answer(id: Json, result: Json) -> String {
  line([#("id", id), #("result", result)])
}

/// Codes of JSON-RPC and of the protocol.
pub type Code {
  ParseError
  MethodNotFound
  InvalidParams
  InternalError
  AuthRequired
}

pub fn error(id: Json, code: Code, message: String) -> String {
  let number = case code {
    ParseError -> -32_700
    MethodNotFound -> -32_601
    InvalidParams -> -32_602
    InternalError -> -32_603
    AuthRequired -> -32_000
  }
  let error =
    json.object([
      #("code", json.int(number)),
      #("message", json.string(message)),
    ])
  line([#("id", id), #("error", error)])
}

pub fn initialized() -> Json {
  let prompts =
    json.object([
      #("image", json.bool(False)),
      #("audio", json.bool(False)),
      #("embeddedContext", json.bool(True)),
    ])
  json.object([
    #("protocolVersion", json.int(version)),
    #(
      "agentCapabilities",
      json.object([
        #("loadSession", json.bool(False)),
        #("promptCapabilities", prompts),
      ]),
    ),
    #(
      "agentInfo",
      json.object([
        #("name", json.string("kumonren")),
        #("title", json.string("Kumonren")),
        #("version", json.string("0.1.0")),
      ]),
    ),
    #("authMethods", json.preprocessed_array([])),
  ])
}

pub fn new_session(session: String) -> Json {
  json.object([#("sessionId", json.string(session))])
}

pub type Stop {
  EndTurn
  Cancelled
}

pub fn stopped(stop: Stop) -> Json {
  let reason = case stop {
    EndTurn -> "end_turn"
    Cancelled -> "cancelled"
  }
  json.object([#("stopReason", json.string(reason))])
}

/// What the client tells of a running prompt.
pub type Update {
  /// The next text of the reply.
  Text(text: String)
  /// A call that waits for the yes of the person.
  Call(id: String, title: String, detail: String)
  /// What became of it.
  CallState(id: String, state: CallState)
}

pub type CallState {
  Running
  Completed
  Refused
}

pub fn update(session: String, update: Update) -> String {
  let fields = case update {
    Text(text) -> [
      #("sessionUpdate", json.string("agent_message_chunk")),
      #("content", text_block(text)),
    ]
    Call(id:, title:, detail:) -> [
      #("sessionUpdate", json.string("tool_call")),
      ..call(id, title, detail)
    ]
    CallState(id:, state:) -> [
      #("sessionUpdate", json.string("tool_call_update")),
      #("toolCallId", json.string(id)),
      #(
        "status",
        json.string(case state {
          Running -> "in_progress"
          Completed -> "completed"
          Refused -> "failed"
        }),
      ),
    ]
  }
  notification("session/update", [
    #("sessionId", json.string(session)),
    #("update", json.object(fields)),
  ])
}

pub const allow = "allow_once"

pub const reject = "reject_once"

/// Asks the editor whether the call may run, once.
pub fn permission(
  number: Int,
  session: String,
  id: String,
  title: String,
  detail: String,
) -> String {
  let option = fn(option, name) {
    json.object([
      #("optionId", json.string(option)),
      #("name", json.string(name)),
      #("kind", json.string(option)),
    ])
  }
  let params =
    json.object([
      #("sessionId", json.string(session)),
      #("toolCall", json.object(call(id, title, detail))),
      #(
        "options",
        json.preprocessed_array(
          list.map([#(allow, "Allow once"), #(reject, "Reject")], fn(one) {
            option(one.0, one.1)
          }),
        ),
      ),
    ])
  line([
    #("id", json.int(number)),
    #("method", json.string("session/request_permission")),
    #("params", params),
  ])
}

fn call(id: String, title: String, detail: String) -> List(#(String, Json)) {
  let content =
    json.object([
      #("type", json.string("content")),
      #("content", text_block(detail)),
    ])
  [
    #("toolCallId", json.string(id)),
    #("title", json.string(title)),
    #("kind", json.string("other")),
    #("status", json.string("pending")),
    #("content", json.preprocessed_array([content])),
  ]
}

fn text_block(text: String) -> Json {
  json.object([#("type", json.string("text")), #("text", json.string(text))])
}

fn notification(method: String, params: List(#(String, Json))) -> String {
  line([
    #("method", json.string(method)),
    #("params", json.object(params)),
  ])
}

fn line(fields: List(#(String, Json))) -> String {
  json.object([#("jsonrpc", json.string("2.0")), ..fields]) |> json.to_string
}
