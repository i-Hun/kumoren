import gleam/erlang/process.{type Subject}
import gleam/http.{type Method, Delete, Get, Post, Put}
import gleam/json
import gleam/list
import gleam/option.{Some}
import identity
import launcher/hosts
import launcher/operation.{type Allowance}
import launcher/router.{type Context, Context}
import sandbox.{type Refusal, Output}
import wisp/simulate

const token = "0123456789abcdef0123456789abcdef"

fn context(outcome: Result(Nil, Refusal)) -> Context {
  let answer = fn(_) { outcome }
  let run = fn(name, command, seconds) {
    assert #(name, command, seconds) == #("a-1", "ls", 5)
    case outcome {
      Ok(Nil) -> Ok(Output("text", 1, sandbox.Exited, sandbox.Cut))
      Error(refusal) -> Error(refusal)
    }
  }
  Context(
    start: fn(_, _) { outcome },
    stop: answer,
    remove: answer,
    state: fn(_) { Ok(sandbox.Absent) },
    run: fn(name, command, seconds, _) { run(name, command, seconds) },
    look: run,
    ready: fn() { Ok(Nil) },
    token:,
    hub_url: "http://127.0.0.1:1",
  )
}

fn call_in(
  context: Context,
  given: String,
  method: Method,
  path: String,
) -> #(Int, String) {
  let body =
    json.object([
      #("command", json.string("ls")),
      #("timeout_seconds", json.int(5)),
    ])
  let response =
    simulate.request(method, "/v1/sandboxes/a-1" <> path)
    |> simulate.header("authorization", "Bearer " <> given)
    |> simulate.json_body(body)
    |> router.handle(context)
  #(response.status, simulate.read_body(response))
}

fn call_as(
  given: String,
  method: Method,
  path: String,
  outcome: Result(Nil, Refusal),
) -> #(Int, String) {
  call_in(context(outcome), given, method, path)
}

fn call(method: Method, path: String) -> #(Int, String) {
  call_as(token, method, path, Ok(Nil))
}

pub fn every_operation_has_an_answer_test() -> Nil {
  assert call(Put, "") == #(204, "")
  assert call(Get, "") == #(200, "{\"state\":\"absent\"}")
  assert call(Post, "/stop") == #(204, "")
  assert call(Delete, "") == #(204, "")
  assert call(Post, "/commands")
    == #(
      200,
      "{\"exit_code\":1,\"timed_out\":false,\"cut\":true,\"output\":\"text\"}",
    )
}

pub fn a_look_leaves_the_hosts_of_a_background_command_in_force_test() -> Nil {
  let book = hosts.new()
  let assert Ok(_) = hosts.start(book)
  let allowed = Some(["mirror.example.com"])
  let assert Ok(Nil) =
    hosts.start_with(book, "a-1", allowed, busy: Nil, start: fn(_) { Ok(Nil) })
  let base = context(Ok(Nil))
  let context =
    Context(..base, run: fn(name, command, seconds, allowance: Allowance) {
      hosts.with(
        book,
        name,
        allowance.hosts,
        busy: sandbox.NotRunning,
        give: fn(_) { Ok(Nil) },
        work: fn() { base.run(name, command, seconds, allowance) },
      )
    })
  assert call_in(context, token, Post, "/looks") == call(Post, "/commands")
  assert hosts.current(book, "a-1") == Ok(allowed)
}

pub fn a_look_does_not_start_a_stopped_sandbox_test() -> Nil {
  let context =
    Context(..context(Error(sandbox.NotRunning)), start: fn(_, _) {
      panic as "started a stopped sandbox"
    })
  assert call_in(context, token, Post, "/looks")
    == #(409, "{\"error\":\"not_running\"}")
}

pub fn wrong_token_is_refused_test() -> Nil {
  assert call_as("other", Post, "/commands", Ok(Nil))
    == #(401, "{\"error\":\"unauthorized\"}")
}

pub fn unknown_paths_are_refused_test() -> Nil {
  assert call(Post, "").0 == 405
  assert call(Get, "/commands").0 == 404
  assert call(Post, "/commands/1").0 == 404
}

pub fn refusals_keep_details_inside_test() -> Nil {
  assert call_as(token, Put, "", Error(sandbox.Failed("socket path")))
    == #(500, "{\"error\":\"internal\"}")
  assert call_as(token, Post, "/commands", Error(sandbox.NotRunning))
    == #(409, "{\"error\":\"not_running\"}")
  assert call_as(token, Post, "/commands", Error(sandbox.Unavailable("lost")))
    == #(503, "{\"error\":\"outcome_unknown\"}")
}

/// Whether a request carries the header of a proof that belongs to its key.
type Proof {
  WithProof
  WithoutProof
}

/// The answer to a request about `name`, and how often it reached the driver.
fn call_with_key(
  key: String,
  method: Method,
  name: String,
  path: String,
  proof: Proof,
) -> #(Int, Int) {
  let reached = process.new_subject()
  let answer = fn(given) {
    assert given == name
    process.send(reached, Nil)
    Ok(Nil)
  }
  let run = fn(name, _, _) {
    let _ = answer(name)
    Ok(Output("text", 0, sandbox.Exited, sandbox.Whole))
  }
  let context =
    Context(
      start: fn(name, _) { answer(name) },
      stop: answer,
      remove: answer,
      state: fn(name) {
        let _ = answer(name)
        Ok(sandbox.Running)
      },
      run: fn(name, command, seconds, _) { run(name, command, seconds) },
      look: run,
      ready: fn() { Ok(Nil) },
      token:,
      hub_url: "http://127.0.0.1:1",
    )
  let body =
    json.object([
      #("command", json.string("ls")),
      #("timeout_seconds", json.int(5)),
    ])
  let request =
    simulate.request(method, "/v1/sandboxes/" <> name <> path)
    |> simulate.header("authorization", "Bearer " <> key)
    |> simulate.json_body(body)
  let request = case proof {
    WithoutProof -> request
    WithProof ->
      request
      |> simulate.header("x-kumonren-turn-id", "turn-a")
      |> simulate.header("x-kumonren-turn-token", "current")
  }
  let response = router.handle(request, context)
  #(response.status, count(reached))
}

fn count(reached: Subject(Nil)) -> Int {
  case process.receive(reached, within: 0) {
    Ok(Nil) -> 1 + count(reached)
    Error(Nil) -> 0
  }
}

const with_a_key = [
  #(Put, ""),
  #(Get, ""),
  #(Post, "/stop"),
  #(Post, "/commands"),
]

pub fn the_key_of_a_sandbox_alone_is_not_a_claim_test() -> Nil {
  let key = identity.sandbox_key(secret: token, name: "a-1")
  use #(method, path) <- list.each(with_a_key)
  assert call_with_key(key, method, "a-1", path, WithoutProof) == #(401, 0)
}

pub fn the_key_of_a_sandbox_opens_no_other_test() -> Nil {
  let key = identity.sandbox_key(secret: token, name: "a-1")
  use #(method, path) <- list.each([#(Delete, ""), ..with_a_key])
  assert call_with_key(key, method, "b-1", path, WithProof) == #(401, 0)
}

pub fn a_turn_cannot_look_even_in_its_own_sandbox_test() -> Nil {
  let key = identity.sandbox_key(secret: token, name: "a-1")
  assert call_with_key(key, Post, "a-1", "/looks", WithProof) == #(401, 0)
}

pub fn the_key_of_a_sandbox_does_not_remove_it_test() -> Nil {
  let key = identity.sandbox_key(secret: token, name: "a-1")
  assert call_with_key(key, Delete, "a-1", "", WithProof) == #(401, 0)
  assert call_with_key(token, Delete, "a-1", "", WithoutProof) == #(204, 1)
}
