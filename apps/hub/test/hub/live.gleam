//// A hub and a model provider that speak real HTTP on this computer, and curl
//// as the reader and the engine: a dropped connection is a real one.

import audit
import ffi
import gleam/bytes_tree
import gleam/dict
import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/http/request.{type Request}
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import hub/config
import hub/context.{type Context, Context}
import hub/public_stream
import hub/router
import hub/support.{type Turn}
import hub/turn_events/watcher
import mist
import models
import pog
import shellout
import wisp
import wisp/wisp_mist

/// What the test tells the provider to do with the request it holds.
pub type Answer {
  Refuse(status: Int)
  Stream(Subject(Subject(Step)))
}

pub type Step {
  Say(String)
  /// Ends the text and the reply.
  End
}

fn start(
  handler: fn(Request(mist.Connection)) -> response.Response(mist.ResponseData),
) -> String {
  let port = process.new_subject()
  let assert Ok(_) =
    mist.new(handler)
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(number, _, _) { process.send(port, number) })
    |> mist.start
  let assert Ok(number) = process.receive(port, within: 5000)
  "http://127.0.0.1:" <> int.to_string(number)
}

/// Every request gives the test a subject and waits there for its answer.
pub fn provider(requests: Subject(Subject(Answer))) -> models.Provider {
  let url =
    start(fn(received: Request(mist.Connection)) {
      let answers = process.new_subject()
      process.send(requests, answers)
      let assert Ok(answer) = process.receive(answers, within: 10_000)
      case answer {
        Refuse(status:) ->
          response.new(status)
          |> response.set_body(mist.Bytes(bytes_tree.new()))
        Stream(streams) ->
          mist.chunked(
            received,
            response.new(200)
              |> response.set_header("content-type", "text/event-stream"),
            fn(steps) { process.send(streams, steps) },
            fn(_, step, connection) {
              let _ = mist.send_chunk(connection, <<chunk(step):utf8>>)
              case step {
                Say(_) -> {
                  // The client keeps a chunk that came in one packet with the
                  // headers until more bytes come.
                  process.sleep(20)
                  let _ = mist.send_chunk(connection, <<": wait\n\n":utf8>>)
                  mist.chunk_continue(Nil)
                }
                End -> mist.chunk_stop()
              }
            },
          )
      }
    })
  let assert Ok(provider) =
    models.openai_provider(
      url:,
      key: "provider-key",
      timeout_ms: 20_000,
      effort: "",
    )
  provider
}

fn chunk(step: Step) -> String {
  case step {
    Say(text) -> {
      let delta = json.object([#("content", json.string(text))])
      let choice = json.object([#("delta", delta)])
      let chunk =
        json.object([
          #("model", json.string(support.model)),
          #("choices", json.preprocessed_array([choice])),
        ])
      "data: " <> json.to_string(chunk) <> "\n\n"
    }
    End ->
      "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":5,\"completion_tokens\":7}}\n\ndata: [DONE]\n\n"
  }
}

/// Lets the held request stream, and gives the subject of its steps.
pub fn stream(requests: Subject(Subject(Answer))) -> Subject(Step) {
  let assert Ok(answers) = process.receive(requests, within: 5000)
  let streams = process.new_subject()
  process.send(answers, Stream(streams))
  let assert Ok(steps) = process.receive(streams, within: 5000)
  steps
}

pub fn refuse(requests: Subject(Subject(Answer)), status: Int) -> Nil {
  let assert Ok(answers) = process.receive(requests, within: 5000)
  process.send(answers, Refuse(status))
}

/// A hub that serves the personal agent.
pub fn personal(db: pog.Connection, provider: models.Provider) -> Context {
  let settings =
    dict.from_list([
      #("KUMONREN_LAUNCHER_URL", "http://launcher:4001"),
      #("LAUNCHER_TOKEN", "launcher-0123456789abcdef0123456789abcdef"),
      ..support.settings()
    ])
  let assert Ok(config) = config.read(support.reader(settings))
  let assert Ok(retry) =
    models.retry_policy(
      max_attempts: 3,
      first_pause_ms: 10,
      send_ms: 1000,
      window_ms: 60_000,
    )
  let assert Ok(Nil) = context.set_budget(db, config)
  let ctx = context.build(db, config, Some(provider))
  support.drain(ctx)
  let ctx = support.in_sandbox(ctx, support.fresh("sandbox"))
  Context(..ctx, claim_seconds: 900, retry:)
}

/// Starts the watcher of the event streams, unless one runs under this name.
pub fn watch(context: Context) -> Nil {
  let _ =
    watcher.start(
      context.watcher,
      audit.positions(context.db, _),
      period_ms: watcher.period_ms,
    )
  Nil
}

/// The hub as `hub.gleam` puts it together. Returns its URL.
pub fn serve(context: Context) -> String {
  watch(context)
  let context = ffi.share(context)
  wisp_mist.handler(router.handle(_, context), wisp.random_string(64))
  |> public_stream.mist_handler(context)
  |> start
}

/// Who ended an answer.
pub type EndedBy {
  Hub
  /// The reader hung up when its time was over.
  Reader
}

fn curl(arguments: List(String)) -> #(String, EndedBy) {
  let result =
    shellout.command(
      run: "curl",
      with: ["--silent", "--no-buffer", ..arguments],
      in: ".",
      opt: [],
    )
  case result {
    Ok(output) -> #(output, Hub)
    // The time given by `--max-time` is over: the reader hung up.
    Error(#(28, output)) -> #(output, Reader)
    Error(#(code, output)) ->
      panic as { "curl " <> int.to_string(code) <> ": " <> output }
  }
}

pub fn post(
  url: String,
  token: String,
  key: String,
  body: String,
) -> #(Int, String) {
  let assert #(output, Hub) =
    curl([
      "--max-time",
      "30",
      "--header",
      "authorization: Bearer " <> token,
      "--header",
      "idempotency-key: " <> key,
      "--header",
      "content-type: application/json",
      "--data-binary",
      body,
      "--write-out",
      "\n%{http_code}",
      url,
    ])
  let assert Ok(#(body, status)) = string.split_once(output, "\n")
  let assert Ok(status) = int.parse(status)
  #(status, body)
}

pub fn engine(
  hub: String,
  turn: Turn,
  action: String,
  body: List(#(String, json.Json)),
) -> #(Int, String) {
  let url = hub <> "/internal/v1/turns/" <> turn.id <> "/" <> action
  post(url, turn.token, "model-1", json.to_string(json.object(body)))
}

pub fn stop(hub: String, session: String, turn: Turn) -> #(Int, String) {
  let url =
    hub <> "/api/v1/sessions/" <> session <> "/turns/" <> turn.id <> "/stop"
  post(url, support.access_token, "model-1", "{}")
}

/// Asks the model in another process: the answer comes when the reply ends.
pub fn ask_model(
  hub: String,
  turn: Turn,
  more: List(#(String, json.Json)),
) -> Subject(#(Int, String)) {
  let answers = process.new_subject()
  let body = list.append(support.model_body(support.model), more)
  process.spawn(fn() {
    process.send(answers, engine(hub, turn, "model-calls", body))
  })
  answers
}

/// One event as a reader gets it. `text` is `None` without the field.
pub type Event {
  Event(id: Int, kind: String, request_id: String, text: Option(Option(String)))
}

pub type Read {
  Read(status: Int, events: List(Event), ended_by: EndedBy)
}

/// Reads the events after a number until the hub ends the stream or the time is
/// over and the reader hangs up.
pub fn read(
  hub: String,
  turn_id: String,
  token: String,
  after: Option(Int),
  seconds: Int,
) -> Read {
  let resumed = case after {
    None -> []
    Some(id) -> ["--header", "last-event-id: " <> int.to_string(id)]
  }
  let #(output, ended_by) =
    curl(
      list.append(resumed, [
        "--max-time",
        int.to_string(seconds),
        "--header",
        "authorization: Bearer " <> token,
        "--write-out",
        "\nstatus: %{http_code}",
        hub <> "/api/v1/turns/" <> turn_id <> "/events",
      ]),
    )
  let lines = string.split(output, "\n")
  let field = fn(name) {
    list.filter_map(lines, fn(line) {
      case string.split_once(line, name <> ": ") {
        Ok(#("", value)) -> Ok(value)
        _ -> Error(Nil)
      }
    })
  }
  let assert [status] = list.filter_map(field("status"), int.parse)
  let ids = list.filter_map(field("id"), int.parse)
  let events =
    list.map2(ids, field("data"), fn(id, data) {
      let assert Ok(event) = json.parse(data, event_decoder(id))
      event
    })
  Read(status:, events:, ended_by:)
}

fn event_decoder(id: Int) -> decode.Decoder(Event) {
  use sequence <- decode.field("sequence", decode.int)
  use kind <- decode.field("kind", decode.string)
  use request_id <- decode.field(
    "facts",
    decode.optionally_at(["request_id"], "", decode.string),
  )
  use text <- decode.optional_field(
    "text",
    None,
    decode.map(decode.optional(decode.string), Some),
  )
  assert sequence == id
  decode.success(Event(id:, kind:, request_id:, text:))
}
