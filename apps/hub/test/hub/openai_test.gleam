//// The API that clients of OpenAI speak (ADR-0117), through a real server.

import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/json
import gleam/list
import gleam/string
import hub/context.{type Context}
import hub/key_support
import hub/live.{End, Say}
import hub/openai_wire.{Message} as wire
import hub/support.{type Turn, Turn}
import people
import shellout

fn ask(
  server: String,
  token: String,
  headers: List(String),
  body: List(#(String, json.Json)),
) -> Subject(String) {
  curl(server <> "/v1/chat/completions", token, [
    "--data",
    json.to_string(json.object(body)),
    "--header",
    "content-type: application/json",
    ..list.flat_map(headers, fn(header) { ["--header", header] })
  ])
}

/// The whole answer with its head, once the hub has ended it.
fn curl(url: String, token: String, more: List(String)) -> Subject(String) {
  let answers = process.new_subject()
  let arguments =
    list.append(
      [
        "--silent",
        "--no-buffer",
        "--include",
        "--max-time",
        "20",
        "--header",
        "authorization: Bearer " <> token,
        ..more
      ],
      [url],
    )
  process.spawn(fn() {
    let assert Ok(output) =
      shellout.command(run: "curl", with: arguments, in: ".", opt: [])
    process.send(answers, output)
  })
  answers
}

fn answer(answers: Subject(String)) -> String {
  let assert Ok(output) = process.receive(answers, within: 25_000)
  output
}

fn request(
  text: String,
  more: List(#(String, json.Json)),
) -> List(#(String, json.Json)) {
  let message =
    json.object([
      #("role", json.string("user")),
      #("content", json.string(text)),
    ])
  [
    #("model", json.string(support.model)),
    #("messages", json.preprocessed_array([message])),
    ..more
  ]
}

fn stream() -> List(#(String, json.Json)) {
  [#("stream", json.bool(True))]
}

/// The turn of the message with this text, once the hub has stored it.
fn claimed(context: Context, text: String, left: Int) -> Turn {
  assert left > 0
  let key = support.fresh("claim")
  case support.claim(context, key) {
    #(200, body) ->
      case support.text_of(body, "question") == text {
        True ->
          Turn(
            id: support.text_of(body, "turn_id"),
            token: support.text_of(body, "token"),
            claim_key: key,
          )
        False -> claimed(context, text, left - 1)
      }
    _ -> {
      process.sleep(20)
      claimed(context, text, left - 1)
    }
  }
}

fn finish(server: String, turn: Turn, text: String) -> Nil {
  let text = json.object([#("text", json.string(text))]) |> json.to_string
  let assert #(200, _) =
    live.engine(server, turn, "finish", [
      #("answer", json.string(text)),
      #("private_draft", json.string("")),
    ])
  Nil
}

/// The content of every chunk of a stream, in order.
fn deltas(output: String) -> List(String) {
  let content = decode.at(["delta", "content"], decode.string)
  let decoder = decode.field("choices", decode.list(content), decode.success)
  string.split(output, "\n")
  |> list.filter_map(fn(line) {
    case line {
      "data: " <> data ->
        case json.parse(data, decoder) {
          Ok([text]) if text != "" -> Ok(text)
          _ -> Error(Nil)
        }
      _ -> Error(Nil)
    }
  })
}

pub fn a_stream_passes_the_reply_on_as_it_comes_test() -> Nil {
  let requests = process.new_subject()
  use database <- support.with_database
  let context = live.personal(database, live.provider(requests))
  let server = live.serve(context)
  let conversation = support.fresh("s")
  let text = "Name the colour " <> conversation

  let answers =
    ask(
      server,
      support.access_token,
      ["x-kumonren-conversation: " <> conversation],
      request(text, stream()),
    )
  let turn = claimed(context, text, 500)
  let model = live.ask_model(server, turn, [#("show_text", json.bool(True))])
  let steps = live.stream(requests)
  process.send(steps, Say("It is "))
  // Longer than a look of the hub, so the two parts go out apart.
  process.sleep(1200)
  process.send(steps, Say("blue."))
  process.send(steps, End)
  let assert Ok(#(200, _)) = process.receive(model, within: 5000)
  finish(server, turn, "It is blue.")

  let output = answer(answers)
  assert string.starts_with(output, "HTTP/1.1 200")
  assert string.contains(output, "content-type: text/event-stream")
  assert string.contains(output, "x-kumonren-conversation: " <> conversation)
  assert deltas(output) == ["It is ", "blue."]
  assert string.contains(output, "\"role\":\"assistant\"")
  assert string.contains(output, "\"id\":\"chatcmpl-" <> turn.id <> "\"")
  assert string.contains(output, "\"finish_reason\":\"stop\"")
  assert string.contains(output, "data: [DONE]")
}

pub fn a_key_gets_the_answer_whole_and_a_repeat_starts_nothing_test() -> Nil {
  let requests = process.new_subject()
  use database <- support.with_database
  let context = live.personal(database, live.provider(requests))
  let server = live.serve(context)
  let key = key_support.key(context, people.local_user.id)
  let again = ["idempotency-key: " <> support.fresh("i")]
  let text = "Count the reports " <> support.fresh("s")

  let answers = ask(server, key.secret, again, request(text, []))
  let turn = claimed(context, text, 500)
  finish(server, turn, "Three.")
  let output = answer(answers)
  assert string.starts_with(output, "HTTP/1.1 200")
  assert string.contains(output, "\"content\":\"Three.\"")
  assert string.contains(output, "\"object\":\"chat.completion\"")
  // The conversation is one of the key.
  let assert Ok(#(_, rest)) =
    string.split_once(output, "x-kumonren-conversation: ")
  let assert Ok(#(name, _)) = string.split_once(rest, "\r\n")
  let #(status, read) = key_support.read(context, key, "sessions/" <> name)
  assert status == 200
  assert string.contains(read, turn.id)

  let repeated = answer(ask(server, key.secret, again, request(text, [])))
  assert string.contains(repeated, "\"content\":\"Three.\"")
  assert string.contains(repeated, "chatcmpl-" <> turn.id)
  let assert #(204, _) = support.claim(context, support.fresh("claim"))
  Nil
}

pub fn what_is_not_taken_is_refused_in_the_shape_of_the_api_test() -> Nil {
  use database <- support.with_database
  let context = live.personal(database, live.provider(process.new_subject()))
  let server = live.serve(context)
  let refused = fn(token, body, status, code) {
    let output = answer(ask(server, token, [], body))
    assert string.starts_with(output, "HTTP/1.1 " <> status) as output
    assert string.contains(output, "\"code\":\"" <> code <> "\"") as output
    assert string.contains(output, "{\"error\":{\"message\":") as output
  }
  let token = support.access_token
  refused("wrong", request("Hello", []), "401", "unauthorized")
  refused(
    token,
    [#("model", json.string("other")), ..list.drop(request("Hello", []), 1)],
    "404",
    "model_not_found",
  )
  let tools = #("tools", json.preprocessed_array([json.object([])]))
  refused(token, request("Hello", [tools]), "400", "invalid_request")
  refused(token, request("  ", []), "422", "empty_text")
  let models = answer(curl(server <> "/v1/models", token, []))
  assert string.contains(models, "\"id\":\"" <> support.model <> "\"")
}

pub fn the_text_of_a_message_holds_what_the_program_said_test() -> Nil {
  let system = Message("system", "Be short.")
  let first = Message("user", "Hello")
  let reply = Message("assistant", "Hi")
  let last = Message("user", "And now?")
  assert wire.text([last], False) == "And now?"
  assert wire.text([system, first, reply, last], False)
    == "A program sent this conversation. Answer its last message.\n\n## system\nBe short.\n\n## user\nHello\n\n## assistant\nHi\n\n## user\nAnd now?"
  // A conversation that goes on knows what was said before.
  assert wire.text([first, reply, last], True) == "And now?"
  let long = Message("user", string.repeat("a", 32_000))
  let cut = wire.text([long, reply, last], False)
  assert string.contains(cut, "were left out")
  assert !string.contains(cut, "aaaa")
  assert string.contains(cut, "## assistant\nHi")
}

pub fn an_answer_is_shown_without_its_object_test() -> Nil {
  assert wire.readable("{\"text\":\"Done.\"}") == "Done."
  assert wire.readable("{\"deltas\":[]}") == "{\"deltas\":[]}"
  assert wire.readable("plain") == "plain"
}

pub fn a_request_is_read_test() -> Nil {
  let parts =
    "{\"model\":\"m\",\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"a\"},{\"type\":\"text\",\"text\":\"b\"}]}],\"tools\":null,\"stream\":true}"
  assert wire.read(parts)
    == Ok(wire.Request("m", [Message("user", "a\nb")], True))
  let picture =
    "{\"model\":\"m\",\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"image_url\"}]}]}"
  assert case wire.read(picture) {
    Error(wire.NotAsked(_)) -> True
    Ok(_) -> False
  }
  let answered =
    "{\"model\":\"m\",\"messages\":[{\"role\":\"assistant\",\"content\":\"a\"}]}"
  assert case wire.read(answered) {
    Error(wire.NotAsked(why)) -> string.contains(why, "`user`")
    Ok(_) -> False
  }
  Nil
}
