//// Behaviour of the OpenAI-compatible adapter against a fake server that
//// speaks real HTTP on this computer.

import gleam/bit_array
import gleam/bytes_tree
import gleam/dict.{type Dict}
import gleam/erlang/process.{type Subject}
import gleam/http/request.{type Request}
import gleam/http/response
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import mist
import models
import models/domain
import models/input as model_input
import models/ports
import models/spare_test
import shellout
import simplifile

const input =
  "{\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"atlas.read\",\"description\":\"Read\",\"parameters\":{\"type\":\"object\"}}}]}"

const reply =
  "{\"model\":\"model-b\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":null,\"tool_calls\":[{\"id\":\"c1\",\"type\":\"function\",\"function\":{\"name\":\"atlas_read\",\"arguments\":\"{}\"}}]}}],\"usage\":{\"prompt_tokens\":5,\"completion_tokens\":7}}"

type Seen {
  Seen(path: String, authorization: String, body: String)
}

/// Serves every request with the same status, headers and body.
fn serve(
  seen: Subject(Seen),
  status: Int,
  headers: List(#(String, String)),
  body: String,
  delay_ms: Int,
) -> Int {
  let port = process.new_subject()
  let assert Ok(_) =
    mist.new(handler(seen, status, headers, body, delay_ms))
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(number, _, _) { process.send(port, number) })
    |> mist.start
  let assert Ok(number) = process.receive(port, within: 5000)
  number
}

fn handler(
  seen: Subject(Seen),
  status: Int,
  headers: List(#(String, String)),
  body: String,
  delay_ms: Int,
) -> fn(Request(mist.Connection)) -> response.Response(mist.ResponseData) {
  fn(received: Request(mist.Connection)) {
    let assert Ok(read) = mist.read_body(received, 100_000)
    let assert Ok(text) = bit_array.to_string(read.body)
    let assert Ok(key) = request.get_header(read, "authorization")
    process.send(seen, Seen(read.path, key, text))
    process.sleep(delay_ms)
    let answer =
      response.new(status)
      |> response.set_body(mist.Bytes(bytes_tree.from_string(body)))
    list.fold(headers, answer, fn(answer, header) {
      response.set_header(answer, header.0, header.1)
    })
  }
}

fn call(
  url: String,
  timeout_ms: Int,
) -> Result(domain.Answer, ports.Interrupted) {
  ask(url, timeout_ms, input, None)
}

/// A call whose text a person watches. Every shown text goes to the subject.
fn watched(
  url: String,
  timeout_ms: Int,
  shown: Subject(String),
) -> Result(domain.Answer, ports.Interrupted) {
  let show = fn(text) {
    process.send(shown, text)
    Ok(Nil)
  }
  ask(url, timeout_ms, input, Some(show))
}

fn ask(
  url: String,
  timeout_ms: Int,
  input: String,
  show: Option(fn(String) -> Result(Nil, ports.NotShown)),
) -> Result(domain.Answer, ports.Interrupted) {
  ask_with(url, timeout_ms, input, dict.new(), show)
}

fn ask_with(
  url: String,
  timeout_ms: Int,
  input: String,
  images: Dict(String, ports.Image),
  show: Option(fn(String) -> Result(Nil, ports.NotShown)),
) -> Result(domain.Answer, ports.Interrupted) {
  let assert Ok(provider) =
    models.openai_provider(url:, key: "secret-key", timeout_ms:, effort: "")
  let assert Ok(input) = model_input.parse(input)
  provider.send(ports.Request(
    request_id: "r-1",
    route: "model-a",
    input:,
    images:,
    max_output_tokens: 100,
    show:,
    cache_hints: False,
  ))
}

fn local(port: Int) -> String {
  "http://127.0.0.1:" <> string.inspect(port) <> "/v1/"
}

fn count(seen: Subject(Seen), wait_ms: Int) -> Int {
  case process.receive(seen, within: wait_ms) {
    Ok(_) -> 1 + count(seen, wait_ms)
    Error(Nil) -> 0
  }
}

pub fn the_answer_carries_the_actual_model_and_tokens_test() -> Nil {
  let seen = process.new_subject()
  let port = serve(seen, 200, [], reply, 0)
  let assert Ok(answer) = call(local(port), 5000)
  assert answer.model == "model-b"
  assert answer.input_tokens == 5
  assert answer.output_tokens == 7
  assert answer.output
    == "{\"content\":\"\",\"reasoning\":\"\",\"tool_calls\":[{\"id\":\"c1\",\"name\":\"atlas.read\",\"arguments\":\"{}\"}],\"cut\":false}"
  let assert Ok(sent) = process.receive(seen, within: 0)
  assert sent.path == "/v1/chat/completions"
  assert sent.authorization == "Bearer secret-key"
  assert string.contains(sent.body, "\"model\":\"model-a\"")
  assert string.contains(sent.body, "\"max_tokens\":100")
  assert string.contains(sent.body, "\"name\":\"atlas_read\"")
  assert !string.contains(sent.body, "secret-key")
}

pub fn the_reasoning_of_a_reply_is_kept_test() -> Nil {
  use #(value, kept) <- list.each([
    #("\"I must read\"", "I must read"),
    #("null", ""),
  ])
  let body =
    string.replace(
      reply,
      "\"content\":null",
      "\"content\":null,\"reasoning_content\":" <> value,
    )
  let port = serve(process.new_subject(), 200, [], body, 0)
  let assert Ok(answer) = call(local(port), 5000)
  assert string.starts_with(
    answer.output,
    "{\"content\":\"\",\"reasoning\":\"" <> kept <> "\",\"tool_calls\":[{",
  )
}

pub fn a_reply_cut_by_the_output_limit_is_marked_test() -> Nil {
  use #(field, cut) <- list.each([
    #("\"finish_reason\":\"length\",", "true"),
    #("\"finish_reason\":\"stop\",", "false"),
    #("\"finish_reason\":null,", "false"),
    #("", "false"),
  ])
  let body =
    string.replace(reply, "{\"message\"", "{" <> field <> "\"message\"")
  let port = serve(process.new_subject(), 200, [], body, 0)
  let assert Ok(answer) = call(local(port), 5000)
  assert string.ends_with(answer.output, "],\"cut\":" <> cut <> "}")
}

/// An assistant message as the provider gets it.
fn sent_message(fields: String) -> String {
  let seen = process.new_subject()
  let port = serve(seen, 200, [], reply, 0)
  let input =
    "{\"messages\":[{\"role\":\"assistant\",\"content\":\"\"" <> fields <> "}]}"
  let assert Ok(_) = ask(local(port), 5000, input, None)
  let assert Ok(sent) = process.receive(seen, within: 0)
  sent.body
}

pub fn the_reasoning_of_a_message_is_sent_back_test() -> Nil {
  let calls =
    ",\"tool_calls\":[{\"id\":\"c1\",\"type\":\"function\",\"function\":{\"name\":\"read\",\"arguments\":\"{}\"}}]"
  let reasoning = ",\"reasoning_content\":\"I must read\""
  use calls <- list.each(["", calls])
  assert string.contains(
    sent_message(reasoning <> calls),
    reasoning <> calls <> "}]",
  )
  assert !string.contains(sent_message(calls), "reasoning_content")
  let empty = ",\"reasoning_content\":\"\""
  assert !string.contains(sent_message(empty <> calls), "reasoning_content")
}

/// The images of a reply stand behind all its results and before what follows,
/// with their exact bytes. The input itself carries only their names.
pub fn an_image_is_sent_behind_the_results_of_its_reply_test() -> Nil {
  let png = ports.Image("image/png", <<0x89, "PNG":utf8, 0, 255>>)
  let gif = ports.Image("image/gif", <<"GIF89a":utf8>>)
  let first = string.repeat("a", 64)
  let second = string.repeat("b", 64)
  let result = fn(id, image) {
    "{\"role\":\"tool\",\"tool_call_id\":\""
    <> id
    <> "\",\"content\":\"ok\""
    <> image
    <> "}"
  }
  let named = fn(name) { ",\"image\":\"" <> name <> "\"" }
  let user = "{\"role\":\"user\",\"content\":\"next\"}"
  let input = fn(first, second) {
    "{\"messages\":["
    <> string.join(
      [result("1", first), result("2", ""), result("3", second), user],
      ",",
    )
    <> "]}"
  }
  let part = fn(name, url) {
    "{\"type\":\"text\",\"text\":\"Image "
    <> string.slice(name, 0, 12)
    <> "\"},{\"type\":\"image_url\",\"image_url\":{\"url\":\"data:"
    <> url
    <> "\"}}"
  }
  let seen = process.new_subject()
  let port = serve(seen, 200, [], reply, 0)
  let images = dict.from_list([#(first, png), #(second, gif)])
  let asked = input(named(first), named(second))
  let assert Ok(_) = ask_with(local(port), 5000, asked, images, None)
  let assert Ok(sent) = process.receive(seen, within: 0)
  let expected =
    [
      result("1", ""),
      result("2", ""),
      result("3", ""),
      "{\"role\":\"user\",\"content\":["
        <> part(first, "image/png;base64,iVBORwD/")
        <> ","
        <> part(second, "image/gif;base64,R0lGODlh")
        <> "]}",
      user,
    ]
    |> string.join(",")
  assert string.contains(sent.body, "\"messages\":[" <> expected <> "]")

  // Nothing is sent without the bytes of every image.
  let images = dict.from_list([#(first, png)])
  assert ask_with(local(port), 5000, asked, images, None)
    == Error(ports.Interrupted(domain.Unusable("unknown_image")))
  assert count(seen, 0) == 0
}

pub fn a_reply_without_usage_has_no_tokens_test() -> Nil {
  let body = "{\"model\":\"m\",\"choices\":[{\"message\":{\"content\":\"a\"}}]}"
  let port = serve(process.new_subject(), 200, [], body, 0)
  let assert Ok(answer) = call(local(port), 5000)
  assert answer.input_tokens == 0
}

pub fn escaped_output_cannot_buy_a_retry_or_spare_test() -> Nil {
  let seen = process.new_subject()
  let body =
    "{\"\\u0075sage\":{\"total_tokens\":8},\"\\u0063hoices\":[{\"message\":{\"content\":\"partial\"}}]}"
  let port = serve(seen, 503, [], body, 0)
  let assert Ok(primary) =
    models.openai_provider(
      url: local(port),
      key: "secret-key",
      timeout_ms: 5000,
      effort: "",
    )
  let result = spare_test.with_http(primary)
  assert count(seen, 0) == 1
  assert result == Error(models.OutcomeUnknown("partial_reply", []))
}

pub fn an_error_status_with_output_is_not_a_refusal_test() -> Nil {
  use body <- list.each([
    reply,
    "data: {\"choices\":[",
    "{\"usage\":{\"total_tokens\":8}}",
    "{\"error\":{\"message\":\"busy\",\"usage\":{}}}",
    "{\"error\":{\"message\":\"busy\"},\"output\":[]}",
    "{\"error\":",
    "partial",
  ])
  let port = serve(process.new_subject(), 503, [], body, 0)
  assert call(local(port), 5000)
    == Error(ports.Interrupted(domain.Lost("partial_reply")))
}

/// A client that repeats a refused request would pay twice.
pub fn a_refusal_is_sent_once_test() -> Nil {
  use #(status, headers, wait) <- list.each([
    #(429, [#("retry-after", "1")], domain.AskedMs(1000)),
    #(503, [#("Retry-After", "1")], domain.AskedMs(1000)),
    #(307, [#("location", "/elsewhere")], domain.NotAsked),
  ])
  let seen = process.new_subject()
  let body =
    "{\"error\":{\"message\":\"secret-key\",\"type\":\"busy\",\"code\":null}}"
  let port = serve(seen, status, headers, body, 0)
  assert call(local(port), 5000)
    == Error(ports.Interrupted(failure: domain.Refused(status:, wait:)))
  assert count(seen, 1500) == 1
}

/// A whole number of seconds within the timer of the BEAM is an ask; anything
/// else, a huge value included, is unreadable.
pub fn retry_after_is_read_as_a_wait_test() -> Nil {
  use #(value, wait) <- list.each([
    #("1", domain.AskedMs(1000)),
    #(" 7 ", domain.AskedMs(7000)),
    #("0", domain.AskedMs(0)),
    #("4294967", domain.AskedMs(4_294_967_000)),
    #("4294968", domain.Unreadable),
    #("999999999999999999999", domain.Unreadable),
    #("-1", domain.Unreadable),
    #("3.5", domain.Unreadable),
    #("soon", domain.Unreadable),
    #("Wed, 21 Oct 2015 07:28:00 GMT", domain.Unreadable),
  ])
  let port = serve(process.new_subject(), 429, [#("Retry-After", value)], "", 0)
  assert call(local(port), 5000)
    == Error(ports.Interrupted(failure: domain.Refused(status: 429, wait:)))
}

pub fn a_slow_provider_times_out_test() -> Nil {
  let seen = process.new_subject()
  let port = serve(seen, 200, [], reply, 1000)
  assert call(local(port), 100)
    == Error(ports.Interrupted(failure: domain.Lost("timeout")))
  assert count(seen, 1500) == 1
}

pub fn an_unreadable_reply_is_named_test() -> Nil {
  use body <- list.each([
    "not json", "{\"model\":\"m\",\"choices\":[]}", "{\"choices\":[]}",
  ])
  let port = serve(process.new_subject(), 200, [], body, 0)
  assert call(local(port), 5000)
    == Error(ports.Interrupted(failure: domain.Lost("invalid_reply")))
}

pub fn a_huge_reply_is_not_decoded_test() -> Nil {
  let body = string.repeat("1", 1_000_001)
  let port = serve(process.new_subject(), 200, [], body, 0)
  assert call(local(port), 5000)
    == Error(ports.Interrupted(failure: domain.Lost("reply_too_large")))
}

pub fn nobody_listening_is_named_test() -> Nil {
  assert call("http://127.0.0.1:1/v1", 5000)
    == Error(ports.Interrupted(failure: domain.NotConnected))
}

pub fn an_untrusted_certificate_is_refused_test() -> Nil {
  let directory = "build/test-tls"
  let assert Ok(Nil) = simplifile.create_directory_all(directory)
  let certificate = directory <> "/certificate.pem"
  let key = directory <> "/key.pem"
  let assert Ok(_) =
    shellout.command(
      run: "openssl",
      with: [
        "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj",
        "/CN=localhost", "-addext", "subjectAltName=IP:127.0.0.1", "-keyout",
        key, "-out", certificate,
      ],
      in: ".",
      opt: [],
    )
  let seen = process.new_subject()
  let port = process.new_subject()
  let assert Ok(_) =
    mist.new(handler(seen, 200, [], reply, 0))
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.with_tls(certfile: certificate, keyfile: key)
    |> mist.after_start(fn(number, _, _) { process.send(port, number) })
    |> mist.start
  let assert Ok(number) = process.receive(port, within: 5000)
  let url = "https://127.0.0.1:" <> string.inspect(number) <> "/v1"
  assert call(url, 5000)
    == Error(ports.Interrupted(failure: domain.Unusable("tls")))
  assert count(seen, 100) == 0
}

type Step {
  Send(BitArray)
  End
  BreakOff
}

/// Serves a chunked reply. Every piece waits until the test asks for it, so the
/// test decides where TCP cuts the reply and what was shown before the next one.
fn serve_stream(seen: Subject(Seen)) -> #(Int, Subject(Subject(Step))) {
  let port = process.new_subject()
  let replies = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(received: Request(mist.Connection)) {
      let assert Ok(read) = mist.read_body(received, 100_000)
      let assert Ok(text) = bit_array.to_string(read.body)
      process.send(seen, Seen(read.path, "", text))
      mist.chunked(
        received,
        response.new(200)
          |> response.set_header("content-type", "text/event-stream"),
        fn(steps) { process.send(replies, steps) },
        fn(_, step, connection) {
          case step {
            End -> mist.chunk_stop()
            BreakOff -> mist.chunk_stop_abnormal("broken off")
            Send(piece) -> {
              let assert Ok(Nil) = mist.send_chunk(connection, piece)
              mist.chunk_continue(Nil)
            }
          }
        },
      )
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(number, _, _) { process.send(port, number) })
    |> mist.start
  let assert Ok(number) = process.receive(port, within: 5000)
  #(number, replies)
}

fn said(content: String) -> BitArray {
  let line =
    "data: {\"model\":\"model-a\",\"choices\":[{\"delta\":{\"content\":\""
    <> content
    <> "\"}}]}\n\n"
  <<line:utf8>>
}

/// The next shown text. The client keeps a chunk that came together with the
/// headers until more bytes come, so a comment follows it.
fn next_shown(steps: Subject(Step), shown: Subject(String)) -> String {
  case process.receive(shown, within: 100) {
    Ok(text) -> text
    Error(Nil) -> {
      process.send(steps, Send(<<": keep-alive\n\n":utf8>>))
      next_shown(steps, shown)
    }
  }
}

/// Asks in another process, so that the test can feed the reply meanwhile.
fn in_background(ask: fn() -> answer) -> Subject(answer) {
  let answers = process.new_subject()
  process.spawn(fn() { process.send(answers, ask()) })
  answers
}

const usage_and_done =
  "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":5,\"completion_tokens\":7}}\n\ndata: [DONE]\n\n"

pub fn a_watched_reply_is_shown_while_it_is_written_test() -> Nil {
  let #(seen, shown) = #(process.new_subject(), process.new_subject())
  let #(port, replies) = serve_stream(seen)
  let answers = in_background(fn() { watched(local(port), 5000, shown) })
  let assert Ok(steps) = process.receive(replies, within: 5000)
  // The first letter of the text is cut in two.
  let assert <<head:bytes-size(56), tail:bytes>> = said("Привет")
  process.send(steps, Send(head))
  assert process.receive(shown, within: 100) == Error(Nil)
  process.send(steps, Send(tail))
  assert next_shown(steps, shown) == "Привет"
  assert process.receive(answers, within: 0) == Error(Nil)
  process.send(steps, Send(said(" 😀")))
  process.send(steps, Send(<<usage_and_done:utf8>>))
  process.send(steps, End)
  assert process.receive(answers, within: 2000)
    == Ok(
      Ok(domain.Answer(
        model: "model-a",
        output: "{\"content\":\"Привет 😀\",\"reasoning\":\"\",\"tool_calls\":[],\"cut\":false}",
        input_tokens: 5,
        output_tokens: 7,
        cache: domain.no_cache,
      )),
    )
  assert process.receive(shown, within: 0) == Ok(" 😀")
  let assert Ok(sent) = process.receive(seen, within: 0)
  assert string.contains(sent.body, "\"stream\":true")
  assert string.contains(
    sent.body,
    "\"stream_options\":{\"include_usage\":true}",
  )
}

pub fn a_stream_keeps_the_output_limit_through_usage_and_done_test() -> Nil {
  use #(reason, cut) <- list.each([
    #("\"length\"", "true"),
    #("\"stop\"", "false"),
    #("null", "false"),
  ])
  let #(port, replies) = serve_stream(process.new_subject())
  let shown = process.new_subject()
  let answers = in_background(fn() { watched(local(port), 5000, shown) })
  let assert Ok(steps) = process.receive(replies, within: 5000)
  process.send(steps, Send(said("half")))
  let finish =
    "data: {\"choices\":[{\"delta\":{},\"finish_reason\":"
    <> reason
    <> "}]}\n\n"
  process.send(steps, Send(<<finish:utf8>>))
  process.send(steps, Send(<<usage_and_done:utf8>>))
  process.send(steps, End)
  let assert Ok(Ok(answer)) = process.receive(answers, within: 2000)
  assert answer.output
    == "{\"content\":\"half\",\"reasoning\":\"\",\"tool_calls\":[],\"cut\":"
    <> cut
    <> "}"
  assert #(answer.input_tokens, answer.output_tokens) == #(5, 7)
  assert received(shown) == ["half"]
}

pub fn an_unwatched_request_asks_for_no_stream_test() -> Nil {
  let seen = process.new_subject()
  let port = serve(seen, 200, [], reply, 0)
  let assert Ok(_) = call(local(port), 5000)
  let assert Ok(sent) = process.receive(seen, within: 0)
  assert !string.contains(sent.body, "stream")
}

/// The connection may close cleanly in the middle, or break.
pub fn a_reply_that_broke_off_is_lost_and_not_repeated_test() -> Nil {
  use #(last, code) <- list.each([
    #(End, "invalid_reply"),
    #(BreakOff, "connection"),
  ])
  let #(seen, shown) = #(process.new_subject(), process.new_subject())
  let #(port, replies) = serve_stream(seen)
  let answers = in_background(fn() { watched(local(port), 5000, shown) })
  let assert Ok(steps) = process.receive(replies, within: 5000)
  process.send(steps, Send(said("a")))
  assert next_shown(steps, shown) == "a"
  process.send(steps, Send(said("b")))
  process.send(steps, last)
  assert process.receive(answers, within: 2000)
    == Ok(Error(ports.Interrupted(domain.Lost(code))))
  assert process.receive(shown, within: 0) == Error(Nil)
  assert count(seen, 100) == 1
}

pub fn a_stream_that_stops_times_out_test() -> Nil {
  let #(port, _) = serve_stream(process.new_subject())
  assert watched(local(port), 300, process.new_subject())
    == Error(ports.Interrupted(domain.Lost("timeout")))
}

pub fn a_text_that_cannot_be_shown_does_not_cost_the_answer_test() -> Nil {
  let #(port, replies) = serve_stream(process.new_subject())
  let shown = process.new_subject()
  let show = fn(text) {
    process.send(shown, text)
    Error(ports.NotShown)
  }
  let answers =
    in_background(fn() { ask(local(port), 5000, input, Some(show)) })
  let assert Ok(steps) = process.receive(replies, within: 5000)
  process.send(steps, Send(said("a")))
  assert next_shown(steps, shown) == "a"
  process.sleep(600)
  process.send(steps, Send(said("b")))
  process.send(steps, Send(said("c")))
  process.send(steps, Send(<<"data: [DONE]\n\n":utf8>>))
  process.send(steps, End)
  let assert Ok(Ok(answer)) = process.receive(answers, within: 2000)
  assert string.contains(answer.output, "\"abc\"")
  assert process.receive(shown, within: 0) == Error(Nil)
}

/// A gateway may answer with one JSON although a stream was asked for.
pub fn a_whole_reply_is_shown_as_one_part_test() -> Nil {
  use #(model, texts) <- list.each([#("model-a", ["hi"]), #("model-b", [])])
  let body =
    "{\"model\":\""
    <> model
    <> "\",\"choices\":[{\"message\":{\"content\":\"hi\"}}]}"
  let shown = process.new_subject()
  let json = [#("content-type", "application/json")]
  let port = serve(process.new_subject(), 200, json, body, 0)
  let assert Ok(answer) = watched(local(port), 5000, shown)
  assert answer.model == model
  assert answer.output
    == "{\"content\":\"hi\",\"reasoning\":\"\",\"tool_calls\":[],\"cut\":false}"
  assert received(shown) == texts
}

fn received(shown: Subject(String)) -> List(String) {
  case process.receive(shown, within: 0) {
    Ok(text) -> [text, ..received(shown)]
    Error(Nil) -> []
  }
}

pub fn a_whole_reply_keeps_its_rules_when_watched_test() -> Nil {
  let answer = fn(body) {
    let port = serve(process.new_subject(), 200, [], body, 0)
    watched(local(port), 5000, process.new_subject())
  }
  assert answer("") == Error(ports.Interrupted(domain.Lost("invalid_reply")))
  assert answer("not json")
    == Error(ports.Interrupted(domain.Lost("invalid_reply")))
  assert answer(string.repeat("1", 1_000_001))
    == Error(ports.Interrupted(domain.Lost("reply_too_large")))
}

pub fn a_refused_stream_is_read_as_any_refusal_test() -> Nil {
  let #(seen, shown) = #(process.new_subject(), process.new_subject())
  let body = "{\"error\":{\"message\":\"secret\"}}"
  let port = serve(seen, 429, [#("Retry-After", "2")], body, 0)
  let wait = domain.AskedMs(2000)
  assert watched(local(port), 5000, shown)
    == Error(ports.Interrupted(domain.Refused(status: 429, wait:)))
  assert received(shown) == []
  assert count(seen, 100) == 1
  assert watched("http://127.0.0.1:1/v1", 5000, shown)
    == Error(ports.Interrupted(domain.NotConnected))
}

/// The body of a request to a model with this effort.
fn body_of(effort: String) -> String {
  let seen = process.new_subject()
  let port = serve(seen, 200, [], reply, 0)
  let assert Ok(provider) =
    models.openai_provider(
      url: local(port),
      key: "secret-key",
      timeout_ms: 5000,
      effort:,
    )
  let assert Ok(input) = model_input.parse(input)
  let assert Ok(_) =
    provider.send(ports.Request(
      request_id: "r-1",
      route: "model-a",
      input:,
      images: dict.new(),
      max_output_tokens: 100,
      show: None,
      cache_hints: False,
    ))
  let assert Ok(sent) = process.receive(seen, within: 0)
  sent.body
}

pub fn a_model_is_asked_to_think_as_hard_as_its_setting_says_test() -> Nil {
  let thinking = body_of("low")
  assert string.contains(thinking, "\"reasoning_effort\":\"low\"")
  // Thinking is part of the output limit, which is sent as before.
  assert string.contains(thinking, "\"max_tokens\":100")
  assert !string.contains(body_of(""), "reasoning_effort")
}

pub fn an_effort_that_is_no_short_word_is_refused_test() -> Nil {
  use effort <- list.each(["Low", "very high", "1", string.repeat("a", 17)])
  assert models.openai_provider(
      url: "http://127.0.0.1:1/v1",
      key: "secret-key",
      timeout_ms: 5000,
      effort:,
    )
    == Error(models.Invalid("effort"))
}
