//// The router, a controllable driver and a hub speaking real HTTP.

import gleam/bit_array
import gleam/bytes_tree
import gleam/dict
import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/http.{type Method, Get, Post, Put}
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import identity
import launcher/operation.{Allowance}
import launcher/router.{type Context, Context}
import mist
import sandbox
import wisp
import wisp/simulate

const token = "testtesttesttesttesttesttesttest"

const output = sandbox.Output("text", 0, sandbox.Exited, sandbox.Whole)

type Event {
  Admit(id: String, action: String, proof: String)
  Finish(id: String)
  Withdraw(id: String, action: String, proof: String)
  Driver(action: String)
}

fn take(from: Subject(a)) -> a {
  let assert Ok(value) = process.receive(from, within: 2000)
  value
}

fn hub(events: Subject(Event), admit: Int, finish: Int) -> String {
  hub_that_withdraws(events, admit, finish, fn() { 204 })
}

fn hub_that_withdraws(
  events: Subject(Event),
  admit: Int,
  finish: Int,
  withdraw: fn() -> Int,
) -> String {
  hub_serving(events, admit, finish, "", withdraw)
}

fn hub_answering(
  events: Subject(Event),
  admit: Int,
  finish: Int,
  admitted: String,
) -> String {
  hub_serving(events, admit, finish, admitted, fn() { 204 })
}

fn hub_serving(
  events: Subject(Event),
  admit: Int,
  finish: Int,
  admitted: String,
  withdraw: fn() -> Int,
) -> String {
  let port = process.new_subject()
  let handle = fn(received: request.Request(mist.Connection)) {
    let assert Ok(read) = mist.read_body(received, 2000)
    assert read.method == Post
    assert request.get_header(read, "authorization") == Ok("Bearer " <> token)
    assert request.get_header(read, "content-type") == Ok("application/json")
    let assert Ok(body) =
      json.parse_bits(read.body, decode.dict(decode.string, decode.string))
    let assert Ok(id) = dict.get(body, "operation_id")
    assert id == string.lowercase(id)
    let assert Ok(bytes) = bit_array.base16_decode(id)
    assert bit_array.bit_size(bytes) == 128
    let status = case read.path {
      "/internal/v1/sandbox-operations/admit" -> {
        let #(action, proof) = proven(body, id)
        process.send(events, Admit(id, action, proof))
        admit
      }
      "/internal/v1/sandbox-operations/withdraw" -> {
        let #(action, proof) = proven(body, id)
        process.send(events, Withdraw(id, action, proof))
        withdraw()
      }
      "/internal/v1/sandbox-operations/finish" -> {
        assert body == dict.from_list([#("operation_id", id)])
        process.send(events, Finish(id))
        finish
      }
      _ -> 404
    }
    let text = case status {
      200 -> admitted
      _ -> ""
    }
    response.new(status)
    |> response.set_body(mist.Bytes(bytes_tree.from_string(text)))
  }
  let assert Ok(_) =
    mist.new(handle)
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(number, _, _) { process.send(port, number) })
    |> mist.start
  "http://127.0.0.1:" <> int.to_string(take(port))
}

/// The action and the token of a request with exactly the right fields.
fn proven(body: dict.Dict(String, String), id: String) -> #(String, String) {
  let assert Ok(action) = dict.get(body, "action")
  let assert Ok(proof) = dict.get(body, "token")
  assert body
    == dict.from_list([
      #("operation_id", id),
      #("sandbox", "a-1"),
      #("action", action),
      #("turn_id", "turn-" <> proof),
      #("token", proof),
    ])
  #(action, proof)
}

fn driver(
  events: Subject(Event),
  action: String,
  value: a,
) -> Result(a, sandbox.Refusal) {
  process.send(events, Driver(action))
  Ok(value)
}

fn context(events: Subject(Event), admit: Int, finish: Int) -> Context {
  Context(
    token:,
    hub_url: hub(events, admit, finish),
    start: fn(_, _) { driver(events, "start", Nil) },
    stop: fn(_) { driver(events, "stop", Nil) },
    remove: fn(_) { driver(events, "remove", Nil) },
    state: fn(_) { driver(events, "state", sandbox.Running) },
    run: fn(_, _, _, _) { driver(events, "command", output) },
    look: fn(_, _, _) { driver(events, "look", output) },
    ready: fn() { driver(events, "state", Nil) },
  )
}

fn scoped(method: Method, path: String, proof: String) -> wisp.Request {
  let key = identity.sandbox_key(secret: token, name: "a-1")
  simulate.request(method, "/v1/sandboxes/a-1" <> path)
  |> simulate.header("authorization", "Bearer " <> key)
  |> simulate.header("x-kumonren-turn-id", "turn-" <> proof)
  |> simulate.header("x-kumonren-turn-token", proof)
}

fn call(context: Context, method: Method, path: String) -> Int {
  let request = scoped(method, path, "current")
  let request = case path {
    "/commands" ->
      simulate.json_body(
        request,
        json.object([
          #("command", json.string("ls")),
          #("timeout_seconds", json.int(5)),
        ]),
      )
    _ -> request
  }
  router.handle(request, context).status
}

pub fn a_delayed_stop_with_a_retired_claim_cannot_reach_the_driver_test() -> Nil {
  let events = process.new_subject()
  let context = context(events, 409, 204)
  let retry = fn() {
    let request = scoped(Post, "/stop", "retired")
    assert router.handle(request, context).status == 401
    let assert Admit(id, "stop", "retired") = take(events)
    id
  }
  assert retry() != retry()
  assert process.receive(events, within: 0) == Error(Nil)
}

pub fn only_a_204_admits_and_an_ambiguous_admission_is_never_retried_test() -> Nil {
  use status <- list.each([200, 503])
  let events = process.new_subject()
  let context = context(events, status, 204)
  assert call(context, Post, "/commands") == 503
  let assert Admit(id, "command", "current") = take(events)
  // The driver was not called, so the launcher knows that nothing runs.
  assert take(events) == Withdraw(id, "command", "current")
  assert process.receive(events, within: 100) == Error(Nil)
}

/// Gives these answers one after another.
fn in_order(answers: List(Int)) -> fn() -> Int {
  let ready = process.new_subject()
  process.spawn(fn() {
    let questions = process.new_subject()
    process.send(ready, questions)
    use answer <- list.each(answers)
    let assert Ok(reply) = process.receive(questions, within: 20_000)
    process.send(reply, answer)
  })
  let questions = take(ready)
  fn() { process.call(questions, 2000, fn(reply) { reply }) }
}

/// Runs a command whose admission the hub answers with 503, and gives these
/// answers to its withdrawals. The last one ends the repeats.
fn withdraws(answers: List(Int)) -> Nil {
  let events = process.new_subject()
  let hub_url = hub_that_withdraws(events, 503, 204, in_order(answers))
  let context = Context(..context(events, 503, 204), hub_url:)
  assert call(context, Post, "/commands") == 503
  let assert Admit(id, "command", "current") = take(events)
  list.each(answers, fn(_) {
    assert process.receive(events, within: 5000)
      == Ok(Withdraw(id, "command", "current"))
  })
  assert process.receive(events, within: 1500) == Error(Nil)
}

pub fn the_launcher_repeats_a_withdrawal_until_the_hub_answers_test() -> Nil {
  withdraws([503, 500, 204])
}

pub fn an_old_hub_without_withdrawals_is_not_asked_again_test() -> Nil {
  withdraws([404])
}

pub fn a_refused_withdrawal_is_not_repeated_test() -> Nil {
  withdraws([409])
}

pub fn the_command_is_parsed_before_admission_test() -> Nil {
  let events = process.new_subject()
  let context = context(events, 204, 204)
  let request =
    scoped(Post, "/commands", "current") |> simulate.json_body(json.object([]))
  assert router.handle(request, context).status == 422
  assert process.receive(events, within: 0) == Error(Nil)
}

pub fn a_finished_operation_releases_its_own_id_test() -> Nil {
  let events = process.new_subject()
  let context = context(events, 204, 204)
  use #(method, path, action, status) <- list.each([
    #(Get, "", "state", 200),
    #(Put, "", "start", 204),
    #(Post, "/commands", "command", 200),
  ])
  assert call(context, method, path) == status
  let assert Admit(id, given, "current") = take(events)
  assert given == action
  assert take(events) == Driver(action)
  assert take(events) == Finish(id)
}

pub fn a_lost_finish_is_not_success_or_a_reason_to_repeat_the_command_test() -> Nil {
  let events = process.new_subject()
  let context = context(events, 204, 503)
  assert call(context, Post, "/commands") == 503
  let assert Admit(id, "command", "current") = take(events)
  assert take(events) == Driver("command")
  assert take(events) == Finish(id)
  assert process.receive(events, within: 0) == Error(Nil)
}

pub fn a_slow_start_then_success_leaves_no_hold_for_the_next_session_test() -> Nil {
  let events = process.new_subject()
  let ready = context(events, 204, 204)
  let changing = Context(..ready, start: fn(_, _) { Error(sandbox.NotReady) })
  let retry = router.handle(scoped(Put, "", "current"), changing)
  assert retry.status == 503
  assert simulate.read_body(retry) == "{\"error\":\"not_ready\"}"
  assert call(ready, Put, "") == 204

  // A successful retry only finishes its own ID. Both must be settled
  // before the hub can grant the sandbox to another session.
  let assert Admit(first, "start", "current") = take(events)
  assert take(events) == Finish(first)
  let assert Admit(second, "start", "current") = take(events)
  assert second != first
  assert take(events) == Driver("start")
  assert take(events) == Finish(second)

  assert router.handle(scoped(Put, "", "next"), ready).status == 204
  let assert Admit(next, "start", "next") = take(events)
  assert take(events) == Driver("start")
  assert take(events) == Finish(next)
}

pub fn an_uncertain_start_or_stop_stays_held_even_after_another_state_read_test() -> Nil {
  let events = process.new_subject()
  let lost = fn(_) { Error(sandbox.Unavailable("lost")) }
  let context =
    Context(
      ..context(events, 204, 204),
      start: fn(name, _) { lost(name) },
      stop: lost,
      state: fn(_) { Ok(sandbox.Stopped) },
    )
  assert call(context, Put, "") == 503
  let assert Admit(_, "start", "current") = take(events)
  assert call(context, Post, "/stop") == 503
  let assert Admit(_, "stop", "current") = take(events)
  assert call(context, Get, "") == 200
  let assert Admit(id, "state", "current") = take(events)
  assert take(events) == Finish(id)
  assert process.receive(events, within: 0) == Error(Nil)
}

fn blocked(
  context: Context,
  started: Subject(Subject(Result(sandbox.Output, sandbox.Refusal))),
) -> Context {
  Context(..context, run: fn(_, _, _, _) {
    let reply = process.new_subject()
    process.send(started, reply)
    take(reply)
  })
}

pub fn losing_the_engine_connection_does_not_lose_a_live_command_test() -> Nil {
  let events = process.new_subject()
  let started = process.new_subject()
  let context = blocked(context(events, 204, 204), started)
  let connection =
    process.spawn_unlinked(fn() { call(context, Post, "/commands") })
  let reply = take(started)
  process.kill(connection)
  let assert Admit(id, "command", "current") = take(events)
  assert process.receive(events, within: 0) == Error(Nil)
  process.send(reply, Ok(output))
  assert take(events) == Finish(id)
}

pub fn a_dead_driver_leaves_its_admission_held_and_admin_access_independent_test() -> Nil {
  let events = process.new_subject()
  let started = process.new_subject()
  let answered = process.new_subject()
  let context = context(events, 204, 204)
  process.spawn(fn() {
    process.send(answered, call(blocked(context, started), Post, "/commands"))
  })
  let assert Ok(driver) = process.subject_owner(take(started))
  let assert Admit(_, "command", "current") = take(events)
  process.kill(driver)
  assert take(answered) == 503

  let ready = simulate.request(Get, "/readyz")
  assert router.handle(ready, context).status == 200
  assert take(events) == Driver("state")
  let admin =
    simulate.request(Post, "/v1/sandboxes/a-1/stop")
    |> simulate.header("authorization", "Bearer " <> token)
  assert router.handle(admin, context).status == 204
  assert take(events) == Driver("stop")
  assert process.receive(events, within: 0) == Error(Nil)
}

pub fn a_command_that_did_not_run_can_be_followed_by_a_start_test() -> Nil {
  let events = process.new_subject()
  let context =
    Context(..context(events, 204, 204), run: fn(_, _, _, _) {
      Error(sandbox.NotRunning)
    })
  assert call(context, Post, "/commands") == 409
  let assert Admit(command, "command", "current") = take(events)
  assert take(events) == Finish(command)
  assert call(context, Put, "") == 204
  let assert Admit(start, "start", "current") = take(events)
  assert take(events) == Driver("start")
  assert take(events) == Finish(start)
}

pub fn parallel_commands_and_stop_wait_for_their_own_quiescence_test() -> Nil {
  let events = process.new_subject()
  let started = process.new_subject()
  let observed = process.new_subject()
  let answered = process.new_subject()
  let context =
    Context(..context(events, 204, 204), state: fn(_) {
      let reply = process.new_subject()
      process.send(observed, reply)
      take(reply)
    })
  process.spawn(fn() {
    process.send(answered, call(blocked(context, started), Post, "/commands"))
  })
  let command = take(started)
  let assert Admit(first, "command", "current") = take(events)
  assert call(context, Post, "/commands") == 200
  let assert Admit(second, "command", "current") = take(events)
  assert first != second
  assert take(events) == Driver("command")
  assert take(events) == Finish(second)

  // Stop returns on acceptance. Only its own operation can finish here.
  assert call(context, Post, "/stop") == 204
  let assert Admit(stop, "stop", "current") = take(events)
  assert take(events) == Driver("stop")
  process.send(take(observed), Ok(sandbox.Changing))
  let stopped = take(observed)
  assert process.receive(events, within: 0) == Error(Nil)
  process.send(stopped, Ok(sandbox.Stopped))
  assert take(events) == Finish(stop)

  // Even an interrupted command needs its own observation *after* it returns.
  process.send(command, Error(sandbox.Unavailable("interrupted")))
  assert take(answered) == 503
  process.send(take(observed), Ok(sandbox.Running))
  let absent = take(observed)
  assert process.receive(events, within: 0) == Error(Nil)
  process.send(absent, Ok(sandbox.Absent))
  assert take(events) == Finish(first)
}

pub fn the_hosts_of_the_hub_reach_the_driver_test() -> Nil {
  let events = process.new_subject()
  let given = process.new_subject()
  let url =
    hub_answering(events, 200, 204, "{\"hosts\":[\"mirror.example.com\"]}")
  let base = context(events, 204, 204)
  let context =
    Context(..base, hub_url: url, run: fn(_, _, _, allowed) {
      process.send(given, allowed)
      Ok(output)
    })
  assert call(context, Post, "/commands") == 200
  assert take(given) == Allowance(Some(["mirror.example.com"]), None, None)
}

pub fn the_image_and_size_of_the_agent_reach_the_driver_test() -> Nil {
  let events = process.new_subject()
  let given = process.new_subject()
  let body = "{\"image\":\"data\",\"size\":\"large\"}"
  let url = hub_answering(events, 200, 204, body)
  let base = context(events, 204, 204)
  let context =
    Context(..base, hub_url: url, run: fn(_, _, _, allowed) {
      process.send(given, allowed)
      Error(sandbox.OtherImage)
    })
  assert call(context, Post, "/commands") == 422
  assert take(given) == Allowance(None, Some("data"), Some("large"))
  // Nothing ran, so the admission is over.
  let assert Admit(..) = take(events)
  let assert Finish(_) = take(events)
  Nil
}
