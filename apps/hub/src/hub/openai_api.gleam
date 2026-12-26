//// The part of the OpenAI API that a client needs to ask the agent (ADR-0117):
//// `GET /v1/models` and `POST /v1/chat/completions`. A request is a message in
//// a conversation, as through the public API, and the key of a program opens
//// the same there. Served by Mist, because an answer may be a stream.

import gleam/bit_array
import gleam/bytes_tree
import gleam/crypto
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http.{Get, Post}
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import gleam/time/timestamp
import hub/api_caller.{type Caller, Browser, Program, TokenHolder}
import hub/context.{type Context}
import hub/conversation_api
import hub/key_access
import hub/key_opening
import hub/openai_stream
import hub/openai_taken.{type Taken, Taken}
import hub/openai_watch as watch
import hub/openai_wire.{Completion} as wire
import hub/session_api
import mist
import wisp

/// Bytes of a request: a client sends its whole history each time.
const body_limit = 2_000_000

/// Looks that a request without a stream waits for its answer: ten minutes,
/// as long as the usual client waits.
const looks_without_stream = 1200

/// Serves what is under `/v1`, and leaves every other request to `otherwise`.
pub fn serve(
  request: Request(mist.Connection),
  context: Context,
  otherwise: fn(Request(mist.Connection)) -> Response(mist.ResponseData),
) -> Response(mist.ResponseData) {
  case request.path_segments(request) {
    ["v1", ..path] -> handle(request, context, path)
    _ -> otherwise(request)
  }
}

fn handle(
  request: Request(mist.Connection),
  context: Context,
  path: List(String),
) -> Response(mist.ResponseData) {
  case api_caller.admit(request, context, "v1"), path, request.method {
    Error(api_caller.Refused(status:, code:)), _, _ ->
      refused(status, code, "the request was not let in: " <> code)
    Ok(_), ["models"], Get -> json_answer(200, wire.models(models(context)))
    Ok(caller), ["chat", "completions"], Post ->
      completions(request, context, caller)
    Ok(_), ["models"], _ | Ok(_), ["chat", "completions"], _ ->
      refused(405, "method_not_allowed", "the method is not allowed here")
    Ok(_), _, _ -> refused(404, "not_found", "there is no such path")
  }
}

fn models(context: Context) -> List(String) {
  context.model_names(context.model, context.additional_models)
}

fn completions(
  request: Request(mist.Connection),
  context: Context,
  caller: Caller,
) -> Response(mist.ResponseData) {
  let asked = {
    use body <- result.try(
      mist.read_body(request, body_limit)
      |> result.replace_error(refused(
        413,
        "request_too_large",
        "the request could not be read or is too large",
      )),
    )
    use text <- result.try(
      bit_array.to_string(body.body)
      |> result.replace_error(invalid("the body is not UTF-8")),
    )
    use asked <- result.try(
      wire.read(text)
      |> result.map_error(fn(wrong) { invalid(wrong.why) }),
    )
    case list.contains(models(context), asked.model) {
      True -> Ok(asked)
      False ->
        Error(refused(
          404,
          "model_not_found",
          "no such model; there is: " <> string.join(models(context), ", "),
        ))
    }
  }
  case asked {
    Error(refusal) -> refusal
    Ok(asked) ->
      case take(request, context, caller, asked) {
        Error(refusal) -> refusal
        Ok(taken) ->
          case asked.stream {
            True -> openai_stream.open(request, context, taken)
            False -> whole(context, taken)
          }
      }
  }
}

fn invalid(why: String) -> Response(mist.ResponseData) {
  refused(400, "invalid_request", why)
}

/// The same key of the program names the same conversation, so a repeat of a
/// request starts no second turn.
fn new_name(request_key: String) -> String {
  let digest = crypto.hash(crypto.Sha256, <<request_key:utf8>>)
  let start = bit_array.slice(digest, 0, 12) |> result.unwrap(digest)
  "openai-" <> { bit_array.base16_encode(start) |> string.lowercase }
}

/// Stores the message of the request in its conversation.
fn take(
  request: Request(mist.Connection),
  context: Context,
  caller: Caller,
  asked: wire.Request,
) -> Result(Taken, Response(mist.ResponseData)) {
  let request_key =
    request.get_header(request, "idempotency-key")
    |> result.lazy_unwrap(fn() {
      crypto.strong_random_bytes(16)
      |> bit_array.base16_encode
      |> string.lowercase
    })
  let given = request.get_header(request, openai_taken.conversation_header)
  let name = result.lazy_unwrap(given, fn() { new_name(request_key) })
  use <- check_name(name)
  let text = wire.text(asked.messages, result.is_ok(given))
  // An installation with one model takes none with a message.
  let model = case context.additional_models {
    [] -> None
    _ -> Some(asked.model)
  }
  // The session, which only the code that opens the conversation learns.
  let opened = process.new_subject()
  let accept = fn(session_id, sandbox_name) {
    process.send(opened, session_id)
    session_api.accept(
      context,
      session_id,
      sandbox_name,
      request_key,
      text,
      None,
      model,
    )
  }
  let answer = open(context, caller, name, accept)
  let body = case answer.body {
    wisp.Text(body) -> body
    wisp.Bytes(_) | wisp.File(..) -> ""
  }
  let sequence = json.parse(body, decode.at(["sequence"], decode.int))
  case answer.status, process.receive(opened, 0), sequence {
    202, Ok(session_id), Ok(sequence) ->
      Ok(Taken(
        asked: watch.Asked(caller:, session_id:, sequence:),
        conversation: name,
        completion: Completion(
          id: "",
          model: asked.model,
          created: now_seconds(),
        ),
      ))
    status, _, _ -> {
      let code =
        json.parse(body, decode.at(["error"], decode.string))
        |> result.unwrap("internal")
      Error(refused(status, code, "the message was not taken: " <> code))
    }
  }
}

fn check_name(
  name: String,
  next: fn() -> Result(Taken, Response(mist.ResponseData)),
) -> Result(Taken, Response(mist.ResponseData)) {
  case wire.is_name(name) {
    True -> next()
    False ->
      Error(invalid(
        openai_taken.conversation_header
        <> " takes 1 to 64 letters, digits, `_` and `-`",
      ))
  }
}

/// A program asks the agent of its key in a conversation of the key; the person
/// with the local token asks their own agent.
fn open(
  context: Context,
  caller: Caller,
  name: String,
  accept: fn(String, String) -> wisp.Response,
) -> wisp.Response {
  case caller {
    Program(person:, key:) -> {
      let agent = key_access.agent_of(key)
      use _, session_id, sandbox_name <- key_opening.opening(
        context,
        person,
        key,
        agent,
        name,
      )
      accept(session_id, sandbox_name)
    }
    TokenHolder | Browser(..) ->
      conversation_api.opened(
        context,
        api_caller.person(caller),
        conversation_api.Personal,
        name,
        accept,
      )
  }
}

fn now_seconds() -> Int {
  let #(seconds, _) =
    timestamp.to_unix_seconds_and_nanoseconds(timestamp.system_time())
  seconds
}

/// The answer in one piece.
fn whole(context: Context, taken: Taken) -> Response(mist.ResponseData) {
  wait_whole(context, taken, watch.start, [], looks_without_stream)
}

fn wait_whole(
  context: Context,
  taken: Taken,
  progress: watch.Progress,
  said: List(String),
  looks: Int,
) -> Response(mist.ResponseData) {
  let #(progress, texts, end) = watch.step(context, taken.asked, progress)
  let said = list.append(said, texts)
  let answer = fn(more) {
    json_answer(
      200,
      wire.whole(
        openai_taken.named(taken.completion, progress),
        string.concat(said) <> more,
      ),
    )
    |> response.set_header(openai_taken.conversation_header, taken.conversation)
  }
  case end {
    Some(watch.Answered) -> answer("")
    Some(watch.Waits) ->
      answer(openai_taken.note_after(
        progress.said,
        wire.waits(taken.conversation),
      ))
    Some(watch.Stopped) ->
      answer(openai_taken.note_after(progress.said, wire.stopped))
    Some(watch.Failed(code)) -> failed(taken, 500, code)
    Some(watch.Lost) -> failed(taken, 500, "conversation_lost")
    None if looks <= 0 -> failed(taken, 504, "timeout")
    None -> {
      process.sleep(openai_taken.look_every_ms)
      wait_whole(context, taken, progress, said, looks - 1)
    }
  }
}

/// A refusal after the message was taken: a repeat would start another turn.
fn failed(
  taken: Taken,
  status: Int,
  code: String,
) -> Response(mist.ResponseData) {
  refused(status, code, openai_taken.failure(taken, code))
  |> response.set_header("x-should-retry", "false")
  |> response.set_header(openai_taken.conversation_header, taken.conversation)
}

/// The status and the code of an error, in the shape of the API.
fn refused(
  status: Int,
  code: String,
  message: String,
) -> Response(mist.ResponseData) {
  json_answer(status, wire.error(status, code, message))
}

fn json_answer(status: Int, body: String) -> Response(mist.ResponseData) {
  response.new(status)
  |> response.set_header("content-type", "application/json")
  |> response.set_header("cache-control", "no-store")
  |> response.set_body(mist.Bytes(bytes_tree.from_string(body)))
}
