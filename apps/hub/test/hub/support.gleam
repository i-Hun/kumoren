//// Helpers of the hub tests: settings, a hub over the test database and
//// requests of the user and of the engine.

import envoy
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/http
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, Some}
import gleam/otp/actor
import gleam/result
import gleam/string
import hub/access
import hub/config.{type Config}
import hub/context.{type Context, Context}
import hub/launcher_setting
import hub/router
import identity
import mcp_hub
import models
import objects
import people
import pog
import rights
import sessions
import simplifile
import storage
import wisp.{type Request, type Response}
import wisp/simulate

pub const access_token = "user-0123456789abcdef0123456789abcdef"

pub const engine_token = "engine-0123456789abcdef0123456789abcdef"

pub const model = "synthetic-model"

/// Ask as the person themselves, without a program or a team key.
pub fn may_open_stream(
  context: Context,
  person: people.Person,
  turn_id: String,
) -> Result(Option(String), access.Undecided) {
  access.may_open_stream(context, turn_id, fn(_) { Ok(Some(person)) })
}

pub fn settings() -> List(#(String, String)) {
  [
    #("DATABASE_URL", "postgres://localhost/kumonren"),
    #("KUMONREN_TOKEN", access_token),
    #("KUMONREN_ENGINE_TOKEN", engine_token),
    #("KUMONREN_TURN_KEY", string.repeat("k", 32)),
    #("KUMONREN_MODEL", model),
    #("KUMONREN_MODEL_PROFILE", "free"),
    // The level that asks the most: most tests are about its questions.
    #("KUMONREN_AUTONOMY", "read"),
    #("KUMONREN_PRICE_VERSION", "test-1"),
    #("KUMONREN_INPUT_PRICE", "1000000"),
    #("KUMONREN_OUTPUT_PRICE", "2000000"),
    #("KUMONREN_MAX_OUTPUT_TOKENS", "1000"),
    #("KUMONREN_CONTEXT_TOKENS", "100000"),
    #("KUMONREN_MODEL_URL", "http://provider.invalid/v1"),
    #("KUMONREN_MODEL_KEY", "provider-key"),
    #("KUMONREN_MODEL_TIMEOUT_SECONDS", "30"),
    #("KUMONREN_BUDGET_MICRO", "1000000000"),
    #("KUMONREN_TURN_LIMIT_MICRO", "1000000"),
    #("KUMONREN_TURN_REQUEST_LIMIT", "12"),
    #("KUMONREN_S3_URL", "http://127.0.0.1:1"),
    #("KUMONREN_S3_REGION", "garage"),
    #("KUMONREN_S3_BUCKET", "kumonren"),
    #("KUMONREN_S3_ACCESS_KEY", "key"),
    #("KUMONREN_S3_SECRET_KEY", "secret"),
  ]
}

pub fn configuration() -> Config {
  let values = dict.from_list(settings())
  let assert Ok(config) = config.read(reader(values))
  config
}

/// A hub whose database is never reached: only the message route works.
pub fn without_database(
  token: String,
  accept_message: context.AcceptMessage,
) -> Context {
  let db = pog.named_connection(process.new_name("no_database"))
  Context(
    ..context.build(db, configuration(), option.None),
    access_token: token,
    accept_message:,
    accept_with_choice: fn(id, key, text, sandbox, _) {
      accept_message(id, key, text, sandbox)
    },
    conversations: nobody_owns(),
    record: fn(_) { Ok(Nil) },
  )
}

/// Every session belongs to the local user, as before there were people.
fn nobody_owns() -> context.Conversations {
  context.Conversations(
    open: fn(_, _, _) { Error(rights.TryAgain) },
    find: fn(_, _) { Error(rights.TryAgain) },
    owner: fn(_) { Error(rights.NotFound) },
    open_team: fn(_, _, _, _) { Error(rights.TryAgain) },
    find_team: fn(_, _, _) { Error(rights.TryAgain) },
    right: fn(_) { Ok(rights.SessionRight("local", option.None, [])) },
    may_use: fn(_, _) { Error(rights.TryAgain) },
    scopes: fn(_) { Error(rights.TryAgain) },
    of_person: fn(_) { Error(storage.Unavailable) },
    of_all: fn() { Error(storage.Unavailable) },
    record_change: fn(_, _) { Error(storage.Unavailable) },
  )
}

pub fn start_database() -> actor.Started(pog.Connection) {
  let assert Ok(url) = envoy.get("DATABASE_URL")
  let assert Ok(pool) = storage.pool(process.new_name("test_pool"), url, 1)
  let assert Ok(started) = pog.start(pool)
  started
}

pub fn database() -> pog.Connection {
  start_database().data
}

/// Give the connection back when a test starts its own replicas.
/// Reads the settings as the hub reads its environment.
pub fn reader(settings: Dict(String, String)) -> fn(String) -> Option(String) {
  fn(name) { dict.get(settings, name) |> option.from_result }
}

pub fn with_database(run: fn(pog.Connection) -> Nil) -> Nil {
  let started = start_database()
  run(started.data)
  process.send_exit(started.pid)
}

pub fn hub(db: pog.Connection, provider: Option(models.Provider)) -> Context {
  let config = configuration()
  let assert Ok(Nil) = context.set_budget(db, config)
  // Turns that a test leaves behind must not come back while others run.
  Context(
    ..context.build(db, config, provider),
    claim_seconds: 900,
    bucket: objects.in_memory(),
  )
}

/// A provider that answers as `answering` and reports each send.
pub fn provider(
  sends: Subject(String),
  answering: String,
  during: fn() -> Nil,
) -> models.Provider {
  models.provider(fn(request) {
    during()
    process.send(sends, request.request_id)
    Ok(models.Answer(
      model: answering,
      output: "synthetic output",
      input_tokens: 100,
      output_tokens: 10,
      cached_input_tokens: 0,
      cache_write_tokens: 0,
    ))
  })
}

pub fn count(sends: Subject(String)) -> Int {
  case process.receive(sends, within: 0) {
    Ok(_) -> 1 + count(sends)
    Error(Nil) -> 0
  }
}

pub fn fresh(prefix: String) -> String {
  prefix <> "-" <> int.to_string(int.random(1_000_000_000))
}

pub fn send(context: Context, request: Request) -> #(Int, String) {
  let response: Response = router.handle(request, context)
  #(response.status, simulate.read_body(response))
}

pub fn post(
  path: String,
  token: String,
  key: String,
  body: List(#(String, json.Json)),
) -> Request {
  simulate.request(http.Post, path)
  |> simulate.header("authorization", "Bearer " <> token)
  |> simulate.header("idempotency-key", key)
  |> simulate.json_body(json.object(body))
}

pub fn read(context: Context, session_id: String) -> #(Int, String) {
  let request =
    simulate.request(http.Get, "/api/v1/sessions/" <> session_id)
    |> simulate.header("authorization", "Bearer " <> access_token)
  send(context, request)
}

pub fn message(
  context: Context,
  session_id: String,
  text: String,
) -> #(Int, String) {
  let path = "/api/v1/sessions/" <> session_id <> "/messages"
  send(context, post(path, access_token, "r-1", [#("text", json.string(text))]))
}

pub fn claim(context: Context, key: String) -> #(Int, String) {
  send(context, post("/internal/v1/turns/claim", engine_token, key, []))
}

/// Sends the message and claims until its own turn comes: turns that other
/// tests left waiting are taken on the way. Returns the key and the answer.
pub fn open_and_claim(
  context: Context,
  session_id: String,
) -> #(String, String) {
  let assert #(202, _) = message(context, session_id, "Compare " <> session_id)
  claim_until(context, "Compare " <> session_id, 1000)
}

pub fn claim_until(
  context: Context,
  question: String,
  left: Int,
) -> #(String, String) {
  let assert True = left > 0
  let key = fresh("claim")
  case claim(context, key) {
    // A turn of another sandbox than ours was given up.
    #(204, _) -> claim_until(context, question, left - 1)
    #(status, body) -> {
      assert status == 200
      case text_of(body, "question") == question {
        True -> #(key, body)
        False -> claim_until(context, question, left - 1)
      }
    }
  }
}

pub type Turn {
  Turn(id: String, token: String, claim_key: String)
}

pub fn claimed(context: Context, session_id: String) -> Turn {
  let #(claim_key, body) = open_and_claim(context, session_id)
  Turn(id: text_of(body, "turn_id"), token: text_of(body, "token"), claim_key:)
}

pub fn call(
  context: Context,
  turn: Turn,
  token: String,
  action: String,
  key: String,
  body: List(#(String, json.Json)),
) -> #(Int, String) {
  let path = "/internal/v1/turns/" <> turn.id <> "/" <> action
  send(context, post(path, token, key, body))
}

pub fn model_body(model: String) -> List(#(String, json.Json)) {
  model_body_with(model, "{\"messages\":[]}")
}

pub fn model_body_with(
  model: String,
  input: String,
) -> List(#(String, json.Json)) {
  [#("model", json.string(model)), #("input", json.string(input))]
}

pub fn tool_body(tool: String, document: String) -> List(#(String, json.Json)) {
  [#("tool", json.string(tool)), #("document", json.string(document))]
}

pub fn finish_body(document: String, value: Int) -> List(#(String, json.Json)) {
  let citation =
    json.object([
      #("report", json.string(document)),
      #("pointer", json.string("/rows/0/sessions")),
      #("value", json.int(value)),
    ])
  let delta = json.object([#("citations", json.array([citation], fn(c) { c }))])
  let answer =
    json.object([#("deltas", json.array([delta], fn(d) { d }))])
    |> json.to_string
  [
    #("answer", json.string(answer)),
    #("private_draft", json.string("private note")),
  ]
}

pub fn first_sessions(source: String) -> Int {
  let row = decode.at(["sessions"], decode.int)
  let assert Ok([value, ..]) =
    json.parse(source, decode.at(["rows"], decode.list(row)))
  value
}

/// Ends every turn that other tests left waiting, so the next claim gets a new
/// one and no sandbox is busy with an old one.
pub fn drain(context: Context) -> Nil {
  drain_of(context.turns, sessions.without_sandboxes)
  drain_of(context.turns, sessions.with_sandboxes)
}

fn drain_of(turns: sessions.TurnStore, sandboxes: sessions.Sandboxes) -> Nil {
  case sessions.claim_turn(turns, fresh("drain"), 900, sandboxes) {
    Ok(sessions.Claimed(turn_id:, claim_number:, ..)) -> {
      let assert Ok(_) =
        sessions.fail_turn(turns, turn_id:, claim_number:, code: "drained")
      drain_of(turns, sandboxes)
    }
    Ok(sessions.NothingToClaim) | Error(_) -> Nil
  }
}

pub const launcher_url = "http://launcher"

/// The same hub with two reports: its turns compare them.
pub fn comparing(context: Context) -> Context {
  Context(..context, reports: ["a", "b"])
}

/// The same hub with a launcher.
pub fn with_sandboxes(context: Context) -> Context {
  let key = identity.sandbox_key(secret: "test", name: _)
  let name_of = fn(person_id) { person_id }
  context.Context(
    ..context,
    sandbox: Some(context.Sandbox(
      url: launcher_url,
      name_of:,
      key:,
      offered: launcher_setting.nothing(),
    )),
  )
}

/// A hub with a launcher whose new sessions of the local user work in the
/// sandbox of this name, so that they do not wait for those of other tests.
pub fn in_sandbox(context: Context, name: String) -> Context {
  let accept = context.accept_message
  let accept_with_choice = context.accept_with_choice
  let name_of = fn(person_id) {
    case person_id == people.local_user.id {
      True -> name
      False -> person_id
    }
  }
  let key = identity.sandbox_key(secret: "test", name: _)
  context.Context(
    ..context,
    sandbox: Some(context.Sandbox(
      url: launcher_url,
      name_of:,
      key:,
      offered: launcher_setting.nothing(),
    )),
    accept_message: fn(session_id, request_key, text, person_id) {
      accept(session_id, request_key, text, name_of(person_id))
    },
    accept_with_choice: fn(session_id, request_key, text, person_id, choice) {
      let name = name_of(person_id)
      accept_with_choice(session_id, request_key, text, name, choice)
    },
  )
}

pub fn text_of(body: String, field: String) -> String {
  let assert Ok(value) = json.parse(body, decode.at([field], decode.string))
  value
}

pub fn document(context: Context) -> #(String, String) {
  let assert Ok(body) =
    simplifile.read("../../docs/acceptance/g0/synthetic-pair/atlas-a.json")
  let name = fresh("report")
  let assert Ok(mcp_hub.Added(..)) =
    mcp_hub.add_document(context.documents, name:, body:)
  #(name, body)
}

pub fn states(context: Context, session_id: String) -> List(sessions.State) {
  let assert Ok(entries) = sessions.read_session(context.turns, session_id:)
  list.filter_map(entries, fn(entry) {
    option.to_result(entry.turn, Nil) |> result.map(fn(turn) { turn.state })
  })
}

/// A database that does not answer.
pub fn nowhere() -> pog.Connection {
  let name = process.new_name("closed_port")
  let url = "postgres://nobody:none@127.0.0.1:1/none"
  let assert Ok(pool) = storage.pool(name, url, 1)
  let assert Ok(started) = pog.start(pool)
  started.data
}
