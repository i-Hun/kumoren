//// One call through the gateway, as the server and the model see it.

import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import mcp_calls.{
  Answered, Failed, NoAnswer, NoReply, Refused, Rejected, TurnedAway,
}
import mcp_calls/call_tool/gateway
import mcp_calls/ports

const any_text = "{\"type\":\"string\"}"

fn call(
  gateway: mcp_calls.Gateway,
  protocol: String,
  arguments: String,
) -> mcp_calls.Outcome {
  call_for(gateway, protocol, arguments, any_text)
}

fn call_for(
  gateway: mcp_calls.Gateway,
  protocol: String,
  arguments: String,
  schema: String,
) -> mcp_calls.Outcome {
  call_with(gateway, protocol, arguments, schema, None)
}

fn call_with(
  gateway: mcp_calls.Gateway,
  protocol: String,
  arguments: String,
  schema: String,
  key: Option(#(String, String)),
) -> mcp_calls.Outcome {
  call_to(gateway, protocol, arguments, schema, key, False)
}

fn call_to(
  gateway: mcp_calls.Gateway,
  protocol: String,
  arguments: String,
  schema: String,
  key: Option(#(String, String)),
  whole: Bool,
) -> mcp_calls.Outcome {
  let assert Ok(output) = json.parse(schema, mcp_calls.output_schema_decoder())
  mcp_calls.call_tool(
    gateway,
    token: "tok",
    call_id: "c1",
    server: "crm",
    tool: "find",
    protocol:,
    key:,
    arguments:,
    output:,
    whole:,
  )
}

fn answered(body: String) -> mcp_calls.Outcome {
  answered_for(any_text, body)
}

fn answered_for(schema: String, body: String) -> mcp_calls.Outcome {
  call_for(fn(_, _) { Ok(body) }, "2026-07-28", "{}", schema)
}

pub fn a_call_is_sent_once_with_the_token_and_its_id_test() -> Nil {
  let sent = process.new_subject()
  let gateway = fn(headers, body) {
    process.send(sent, #(headers, body))
    Error(NoReply)
  }
  assert call(gateway, "2026-07-28", "{\"id\":7}") == NoAnswer
  let assert Ok(#(headers, body)) = process.receive(sent, 0)
  assert process.receive(sent, 0) == Error(Nil)
  let header = list.key_find(headers, _)
  assert header("authorization") == Ok("Bearer tok")
  assert header("mcp-protocol-version") == Ok("2026-07-28")
  assert header("mcp-method") == Ok("tools/call")
  assert header("mcp-name") == Ok("crm_find")
  let text = fn(path) { json.parse(body, decode.at(path, decode.string)) }
  assert text(["method"]) == Ok("tools/call")
  assert text(["params", "name"]) == Ok("crm_find")
  assert text(["params", "_meta", "kumonren.dev/call"]) == Ok("c1")
  assert text(["params", "_meta", "io.modelcontextprotocol/protocolVersion"])
    == Ok("2026-07-28")
  assert json.parse(body, decode.at(["params", "arguments", "id"], decode.int))
    == Ok(7)
  // The token is for the gateway, not for the server.
  assert !string.contains(body, "tok\"")
}

pub fn an_older_server_gets_no_newer_fields_test() -> Nil {
  let sent = process.new_subject()
  let gateway = fn(headers, body) {
    process.send(sent, #(headers, body))
    Error(NoReply)
  }
  let _ = call(gateway, "2025-11-25", "{}")
  let assert Ok(#(_, body)) = process.receive(sent, 0)
  assert string.contains(body, "kumonren.dev/call")
  assert !string.contains(body, "io.modelcontextprotocol")
}

pub fn a_key_is_one_more_header_and_not_in_the_body_test() -> Nil {
  let sent = process.new_subject()
  let gateway = fn(headers, body) {
    process.send(sent, #(headers, body))
    Error(NoReply)
  }
  let with = fn(key) {
    let _ = call_with(gateway, "2025-11-25", "{}", any_text, key)
    let assert Ok(request) = process.receive(sent, 0)
    request
  }
  let #(headers, body) = with(Some(#("x-kumonren-key", "s3cret")))
  assert list.key_find(headers, "x-kumonren-key") == Ok("s3cret")
  assert !string.contains(body, "s3cret")
  let #(without, _) = with(None)
  assert list.length(without) == list.length(headers) - 1
}

pub fn arguments_that_are_no_object_are_not_sent_test() -> Nil {
  let gateway = fn(_, _) { panic as "sent" }
  assert call(gateway, "2026-07-28", "[]") == NoAnswer
}

pub fn the_texts_of_the_answer_go_to_the_model_test() -> Nil {
  let result = fn(result) {
    answered("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":" <> result <> "}")
  }
  assert result(
      "{\"content\":[{\"type\":\"text\",\"text\":\"a\"},{\"type\":\"image\",\"data\":\"x\"},{\"type\":\"text\",\"text\":\"b\"}]}",
    )
    == Answered("a\n[not a text, not shown]\nb")
  assert result("{\"content\":[]}") == Answered("done, without a text")
  assert result(
      "{\"isError\":true,\"content\":[{\"type\":\"text\",\"text\":\"no such id\"}]}",
    )
    == Answered("the tool failed: no such id")
  assert result("{\"content\":[],\"structuredContent\":{\"id\":7}}")
    == Answered("done, without a text")
  assert result("{\"isError\":true,\"content\":[]}")
    == Answered("the tool failed, without a text")
  assert result("{\"resultType\":\"input_required\",\"content\":[]}")
    == Answered("the tool needs input that we cannot give")
}

pub fn a_no_of_the_hub_is_not_an_answer_of_the_tool_test() -> Nil {
  let body = fn(failed, text) {
    "{\"id\":1,\"result\":{\"isError\":"
    <> failed
    <> ",\"content\":[{\"type\":\"text\",\"text\":\""
    <> text
    <> "\"}]}}"
  }
  let text = "kumonren refused: needs_yes"
  assert answered(body("true", text)) == Refused("needs_yes")
  assert answered(body("false", text)) == Answered(text)
  assert answered(body("true", "kumonren refused: customer SECRET"))
    == Refused("unknown")
  assert answered(body("true", "kumonren refused: " <> string.repeat("a", 41)))
    == Refused("unknown")
}

pub fn an_error_says_nothing_about_the_server_test() -> Nil {
  assert answered(
      "{\"id\":1,\"error\":{\"code\":-32603,\"message\":\"customer SECRET\"}}",
    )
    == Failed
  assert answered("<html>") == NoAnswer
  assert answered("{}") == NoAnswer
}

pub fn only_the_fields_of_the_schema_go_to_the_model_test() -> Nil {
  let answered = fn(result: String) -> mcp_calls.Outcome {
    let schema =
      "{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"integer\"}}}"
    answered_for(schema, "{\"id\":1,\"result\":{" <> result <> "}}")
  }
  let more = "{\"id\":7}\n[the answer had more, which you may not see]"
  let text = "\"content\":[{\"type\":\"text\",\"text\":\"SECRET\"}]"
  let failed = ",\"isError\":true"
  // The text of an answer repeats its fields, so it counts only alone.
  assert answered(text <> ",\"structuredContent\":{\"id\":7}")
    == Answered("{\"id\":7}")
  assert answered(
      text <> ",\"structuredContent\":{\"id\":7,\"name\":\"SECRET\"}",
    )
    == Answered(more)
  let as_text =
    "\"content\":[{\"type\":\"text\",\"text\":\"{\\\"id\\\":7,\\\"name\\\":\\\"SECRET\\\"}\"}]"
  assert answered(as_text) == Answered(more)
  assert answered(as_text <> ",\"structuredContent\":null") == Answered(more)
  assert answered(as_text <> failed) == Answered("the tool failed: " <> more)
  let hidden = "is not shown: it is not what the tool is allowed to show"
  assert answered(text) == Answered("done. The answer " <> hidden)
  assert answered(text <> failed)
    == Answered("the tool failed. Its message " <> hidden)
  // The server chooses the type of a part too.
  assert answered("\"content\":[{\"type\":\"SECRET\"}]")
    == Answered("done. The answer " <> hidden)
  assert answered("\"content\":[]") == Answered("done, without a text")
}

pub fn the_answer_may_come_as_a_stream_test() -> Nil {
  let stream =
    "event: message\r\ndata: {\"method\":\"notifications/progress\"}\r\n\r\nid: 2\r\ndata: {\"id\":1,\r\ndata: \"result\":{\"content\":[{\"type\":\"text\",\"text\":\"late\"}]}}\r\n\r\n"
  assert answered(stream) == Answered("late")
}

pub fn a_long_answer_is_cut_between_letters_test() -> Nil {
  let body = fn(text) {
    "{\"id\":1,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\""
    <> text
    <> "\"}]}}"
  }
  let whole = string.repeat("a", 20_000)
  assert answered(body(whole)) == Answered(whole)
  let assert Answered(cut) = answered(body("a" <> string.repeat("й", 10_000)))
  assert string.starts_with(cut, "a" <> string.repeat("й", 9999) <> "\n[cut")
  assert string.contains(cut, "20001 bytes")
  assert answered(body("a\\u0000b")) == Answered("ab")
  assert answered(body("\\u0000")) == Answered("done, without a text")
}

/// A program reads the answer out of a file: it needs all of it, and has to know
/// when it is not the answer.
pub fn an_answer_for_a_program_test() -> Nil {
  let answer = fn(schema: String, body: String, whole: Bool) -> String {
    let gateway = fn(_, _) { Ok(body) }
    let assert Answered(text) =
      call_to(gateway, "2026-07-28", "{}", schema, None, whole)
    text
  }
  let says = fn(text, failed) {
    "{\"id\":1,\"result\":{\"isError\":"
    <> failed
    <> ",\"content\":[{\"type\":\"text\",\"text\":\""
    <> text
    <> "\"}]}}"
  }
  let long = string.repeat("a", 262_144)
  assert answer(any_text, says(long, "false"), True)
    == "{\"answer\":\"" <> long <> "\"}"
  assert string.contains(answer(any_text, says(long, "false"), False), "\n[cut")
  assert answer(any_text, says(long <> "a", "false"), True)
    == "{\"error\":\"done. The answer is not here: it has 262145 bytes, the limit is 262144\"}"
  assert answer(any_text, says("no", "true"), True)
    == "{\"error\":\"the tool failed: no\"}"
  assert answer(any_text, says("", "false"), True) == "{\"answer\":\"\"}"
  let schema =
    "{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"integer\"}}}"
  let body =
    "{\"id\":1,\"result\":{\"content\":[],\"structuredContent\":{\"id\":7,\"name\":\"Ivan\"}}}"
  assert answer(schema, body, True)
    == "{\"left_out\":true,\"answer\":\"{\\\"id\\\":7}\"}"
  assert answer(any_text, body, True) == "{\"left_out\":true,\"answer\":\"\"}"
  assert string.starts_with(
    answer(schema, says("Ivan", "false"), True),
    "{\"error\":\"done. The answer is not shown",
  )
  assert string.starts_with(answer(schema, body, False), "{\"id\":7}\n[")
}

/// A server may answer with the file that it read, and not with a text about it.
pub fn a_text_file_in_the_answer_is_text_test() -> Nil {
  let part = fn(resource) {
    "{\"type\":\"resource\",\"resource\":" <> resource <> "}"
  }
  let result = fn(parts) {
    answered(
      "{\"id\":1,\"result\":{\"content\":[" <> string.join(parts, ",") <> "]}}",
    )
  }
  assert result([
      "{\"type\":\"text\",\"text\":\"read\"}",
      part("{\"uri\":\"repo://a\",\"mimeType\":\"text/plain\",\"text\":\"b\"}"),
    ])
    == Answered("read\nb")
  assert result([part("{\"uri\":\"repo://a\",\"blob\":\"AAAA\"}")])
    == Answered("[not a text, not shown]")
}

/// The gateway passes on what a server answers when it refuses a request.
pub fn a_status_of_refusal_says_that_the_work_was_not_done_test() -> Nil {
  let page = <<"<title>Attention Required! | Cloudflare</title>":utf8>>
  assert gateway.read(403, page) == Error(ports.TurnedAway(403))
  assert gateway.read(401, <<255>>) == Error(ports.TurnedAway(401))
  assert gateway.read(429, <<"{\"error\":{}}":utf8>>)
    == Error(ports.TurnedAway(429))
  let hub = "{\"result\":\"kumonren refused: needs_yes\"}"
  assert gateway.read(403, <<hub:utf8>>) == Ok(hub)
  assert gateway.read(500, <<"broken":utf8>>) == Ok("broken")
  assert gateway.read(200, <<255>>) == Error(ports.ReplyNotText)
  let refusing = fn(_, _) { Error(TurnedAway(403)) }
  assert call(refusing, "2025-11-25", "{}") == Rejected(403)
}
