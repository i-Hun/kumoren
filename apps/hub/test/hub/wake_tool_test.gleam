//// A real claim and a launcher that answers only administrator looks.

import agent_loop
import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/company_people
import hub/context.{type Context, Context}
import hub/key_support
import hub/send_support
import hub/support
import mist
import trigger_wakes

fn with_launcher(run: fn(Context, String, support.Turn) -> Nil) -> Nil {
  use db <- support.with_database
  let name = support.fresh("box")
  let context = support.in_sandbox(support.hub(db, None), name)
  let ports = process.new_subject()
  let assert Ok(server) =
    mist.new(fn(received: request.Request(mist.Connection)) {
      let assert Ok(read) = mist.read_body(received, 100_000)
      let assert Ok(body) = bit_array.to_string(read.body)
      let command = support.text_of(body, "command")
      let authorized =
        received.method == http.Post
        && received.path == "/v1/sandboxes/" <> name <> "/looks"
        && request.get_header(received, "authorization") == Ok("Bearer secret")
      let code = case command == agent_loop.look_command(7, "ready") {
        True -> 0
        False -> 91
      }
      let text =
        json.object([
          #("exit_code", json.int(code)),
          #("cut", json.bool(False)),
          #("timed_out", json.bool(False)),
          #("output", json.string("-\nrunning\n")),
        ])
        |> json.to_string
      let status = case authorized, command == agent_loop.look_command(9, "") {
        False, _ -> 401
        True, True -> 503
        True, False -> 200
      }
      response.new(status)
      |> response.set_body(mist.Bytes(bytes_tree.from_string(text)))
    })
    |> mist.bind("127.0.0.1")
    |> mist.port(0)
    |> mist.after_start(fn(port, _, _) { process.send(ports, port) })
    |> mist.start
  let assert Ok(port) = process.receive(ports, 2000)
  let assert Some(box) = context.sandbox
  let url = "http://127.0.0.1:" <> int.to_string(port)
  let context =
    Context(
      ..context,
      sandbox: Some(context.Sandbox(..box, url:)),
      launcher_token: Some("secret"),
    )
  support.drain(context)
  let session = support.fresh("wake")
  run(context, session, support.claimed(context, session))
  process.unlink(server.pid)
  process.send_exit(server.pid)
}

fn ask(
  context: Context,
  turn: support.Turn,
  arguments: String,
) -> #(Int, String) {
  support.call(context, turn, turn.token, "send", "send", [
    #("call_id", json.string("c1")),
    #("tool", json.string("wake")),
    #("arguments", json.string(arguments)),
  ])
}

fn pending(context: Context, session: String) -> List(trigger_wakes.Wake) {
  let assert Ok(wakes) = trigger_wakes.open(context.db)
  list.filter(wakes, fn(wake) { wake.session_id == session })
}

pub fn the_same_call_adds_only_one_wake_and_never_asks_test() -> Nil {
  use context, session, turn <- with_launcher
  let call = fn() {
    ask(context, turn, "{\"process\":7,\"line\":\"ready\"}")
    |> send_support.content
  }
  let answer = call()
  assert answer
    == "A new turn starts in this conversation when process 7 ends or prints the line."
  assert call() == answer
  let assert [wake] = pending(context, session)
  assert wake.process == 7
  assert wake.line == "ready"
  assert wake.person_id == "local"
  let assert Some(box) = context.sandbox
  assert wake.sandbox_name == box.name_of("local")
  assert send_support.cards(context, session) == []
  let assert Ok(Nil) = trigger_wakes.end(context.db, wake.id, "sent")
  Nil
}

pub fn bad_arguments_an_unknown_process_and_a_failed_look_add_nothing_test() -> Nil {
  use context, session, turn <- with_launcher
  let call = fn(args) { ask(context, turn, args) |> send_support.content }
  assert call("{\"process\":8}") == "not done: no such process"
  assert string.starts_with(call("{\"process\":9}"), "not done: ")
  list.each(
    [
      "{}", "{\"process\":0}", "{\"process\":-2}", "{\"process\":\"7\"}",
      "{\"process\":7,\"line\":42}", "{\"process\":7,\"line\":\"one\\ntwo\"}",
      "{\"process\":7,\"line\":\"ready\",\"another\":true}",
    ],
    fn(args) {
      let text = call(args)
      assert string.starts_with(text, "not done: ")
      assert text != "not done: no such process"
    },
  )
  assert pending(context, session) == []
}

pub fn a_key_paying_for_the_turn_cannot_call_wake_test() -> Nil {
  use db <- support.with_database
  let context = support.with_sandboxes(support.hub(db, None))
  support.drain(context)
  let key = key_support.key(context, company_people.someone(db, "Ann").id)
  let turn = key_support.asked(context, key, "orders")
  assert ask(context, turn, "{\"process\":7}").0 == 403
}
