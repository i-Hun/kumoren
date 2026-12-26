//// How many statements a request of an engine costs. PostgreSQL plans each of
//// them anew, so their number is what a busy installation pays for.

import gleam/erlang/process.{type Subject}
import gleam/http
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{Some}
import gleam/string
import hub/api_caller
import hub/context.{Context}
import hub/statement_counter
import hub/support
import hub/turn_events/stream
import models
import wisp/simulate

const launcher = "launcher-0123456789abcdef0123456789abcdef"

fn slow_provider(parts: Int) -> models.Provider {
  models.provider(fn(request) {
    let assert Some(show) = request.show
    int.range(from: 0, to: parts, with: Nil, run: fn(_, _) {
      let assert Ok(Nil) = show("part")
      Nil
    })
    Ok(models.Answer(
      model: support.model,
      output: "synthetic output",
      input_tokens: 100,
      output_tokens: 10,
      cached_input_tokens: 0,
      cache_write_tokens: 0,
    ))
  })
}

pub fn a_request_of_an_engine_costs_no_more_statements_than_before_test() -> Nil {
  use db, heard <- statement_counter.with_database
  let ctx = support.hub(db, Some(slow_provider(8)))
  support.drain(ctx)
  let sandbox = support.fresh("sandbox")
  let ctx = support.in_sandbox(ctx, sandbox)
  let ctx = Context(..ctx, launcher_token: Some(launcher))
  let session = support.fresh("s")
  // Every session of a company has an owner.
  let assert Ok(_) = ctx.conversations.open("local", session, session)
  let turn = support.claimed(ctx, session)
  let cost = fn(action: String, key: String, body: List(#(String, Json))) -> Int {
    use <- count(heard)
    let assert #(200, _) =
      support.call(ctx, turn, turn.token, action, key, body)
    Nil
  }

  // The person's right (2), whose key pays (1), that key (1), whether a part of
  // a split may go on (1) and the claim (1).
  assert cost("renew", "r", []) == 6
  // The right, the key, the allowance of the turn (1), the locked claim and the
  // messages in one transaction.
  assert cost("steering", "s", []) == 10
  assert cost("events", "e-1", events(["hello"])) == 7
  // Each further event is one read and one write.
  assert cost("events", "e-2", events(["a", "b", "c"])) == 11
  // It also reads the model of the session and whose key pays for it (2).
  // Two more reads for sizing: count replies and look for a previous done turn.
  assert cost("context", "c", [#("tools_bytes", json.int(10))]) == 13
  // Eight parts of the reply are 40 of them.
  let shown = [
    #("show_text", json.bool(True)),
    ..support.model_body(support.model)
  ]
  // One waits for the disk after the settlement, outside of its transaction.
  // The key is checked for access and counted again at reservation, which asks
  // once more whose key pays. The model of the session is read first (2).
  assert cost("model-calls", "model-1", shown) == 80

  // The right and key are asked once, then the claim, scopes and list.
  assert cost("skills", "k", [#("action", json.string("list"))]) == 10
  // Check the claim before upload, then lock it again to keep the file.
  let file = [
    #("action", json.string("send")),
    #("name", json.string("a.txt")),
    #("content", json.string("aGVsbG8=")),
  ]
  assert cost("files", "f", file) == 17

  let id = int.to_string(int.random(1_000_000_000)) |> string.pad_start(32, "0")
  let launch = fn(path: String, fields: List(#(String, Json))) -> Int {
    use <- count(heard)
    let request =
      simulate.request(http.Post, "/internal/v1/sandbox-operations/" <> path)
      |> simulate.header("authorization", "Bearer " <> launcher)
      |> simulate.json_body(json.object(fields))
    assert support.send(ctx, request) == #(204, "")
  }
  let admitted =
    launch("admit", [
      #("operation_id", json.string(id)),
      #("turn_id", json.string(turn.id)),
      #("token", json.string(turn.token)),
      #("sandbox", json.string(sandbox)),
      #("action", json.string("command")),
    ])
  assert admitted == 12
  assert launch("finish", [#("operation_id", json.string(id))]) == 1

  let page = {
    use <- count(heard)
    let assert stream.Send(..) =
      stream.next(ctx, api_caller.TokenHolder, session, turn.id, 0)
    Nil
  }
  assert page == 5
}

fn events(texts: List(String)) -> List(#(String, Json)) {
  let said = fn(text: String) -> Json {
    json.object([#("kind", json.string("user")), #("text", json.string(text))])
  }
  [#("events", json.array(texts, said))]
}

fn count(heard: Subject(String), work: fn() -> Nil) -> Int {
  statement_counter.statements(heard, work) |> list.length
}
