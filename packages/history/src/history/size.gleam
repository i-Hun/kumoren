//// How much room a message takes in a request. Pure.

import gleam/bit_array
import gleam/int
import gleam/json.{type Json}
import gleam/option.{type Option, None, Some}
import gleam/string
import history/domain.{
  type Message, type ToolCall, ModelReply, System, ToolResult, User,
}

/// Room around one serialized message: the chat template markers and the
/// envelope of the request (`model`, `max_tokens`, the separators). The bytes
/// of the message JSON are charged separately, so a token, which holds at
/// least one byte, stays within the estimate.
const message_room = 16

/// What the provider counted for the last measured request: its tokens and the
/// bytes of its input.
pub type Density {
  Density(tokens: Int, bytes: Int)
}

/// A token holds rarely more bytes than this; a smaller count is not believed.
const most_bytes_per_token = 8

/// The tokens of something of `estimate` bytes that the provider has seen. A
/// tenth is added for text denser than the request as a whole, and the result
/// never exceeds the estimate. Without a measurement the estimate stands.
pub fn weigh(estimate: Int, density: Option(Density)) -> Int {
  case density {
    Some(Density(tokens:, bytes:)) if tokens > 0 && bytes > 0 -> {
      let scaled = { estimate * tokens * 11 + bytes * 10 - 1 } / { bytes * 10 }
      int.clamp(scaled, min: estimate / most_bytes_per_token, max: estimate)
    }
    Some(Density(..)) | None -> estimate
  }
}

/// Bytes the text takes in the JSON message, without the quotes around it.
/// The caller keeps the stored summary within `summary_bytes` by this count.
pub fn escaped_bytes(text: String) -> Int {
  let quoted = json.to_string(json.string(text))
  bit_array.byte_size(bit_array.from_string(quoted)) - 2
}

/// The most tokens a message can take. Every token holds at least one byte,
/// so the serialized JSON message is the bound; the room covers the chat
/// template and the request envelope. The same shape as in
/// `models/complete/body`. An image of the message is not in it.
pub fn estimate(message: Message) -> Int {
  let encoded = json.to_string(message_json(message))
  bit_array.byte_size(bit_array.from_string(encoded)) + message_room
}

fn message_json(message: Message) -> Json {
  case message {
    System(text) ->
      json.object([
        #("role", json.string("system")),
        #("content", json.string(text)),
      ])
    User(text) ->
      json.object([
        #("role", json.string("user")),
        #("content", json.string(text)),
      ])
    ModelReply(text:, reasoning:, tool_calls:) -> {
      let calls = [#("tool_calls", json.array(tool_calls, call_json))]
      let rest = case reasoning {
        "" -> calls
        _ -> [#("reasoning_content", json.string(reasoning)), ..calls]
      }
      json.object([
        #("role", json.string("assistant")),
        #("content", json.string(text)),
        ..rest
      ])
    }
    ToolResult(call_id:, content:, ..) ->
      json.object([
        #("role", json.string("tool")),
        #("tool_call_id", json.string(call_id)),
        #("content", json.string(content)),
      ])
  }
}

fn call_json(call: ToolCall) -> Json {
  json.object([
    #("id", json.string(call.id)),
    #("type", json.string("function")),
    #(
      "function",
      json.object([
        #("name", json.string(string.replace(call.name, ".", "_"))),
        #("arguments", json.string(call.arguments)),
      ]),
    ),
  ])
}
