import gleam/dynamic/decode
import gleam/http.{Delete, Put}
import gleam/json
import gleam/option.{type Option, None, Some}
import hub/context.{type Context}
import hub/support.{type Turn}
import sessions
import wisp/simulate

fn path(id: String) -> String {
  "/api/v1/sessions/" <> id
}

fn send(ctx: Context, id: String, text: String) -> Nil {
  let request =
    support.post(path(id) <> "/messages", support.access_token, text, [
      #("text", json.string(text)),
    ])
  assert support.send(ctx, request).0 == 202
}

fn cancel(ctx: Context, id: String, sequence: String) -> #(Int, String) {
  simulate.request(Delete, path(id) <> "/messages/" <> sequence)
  |> simulate.header("authorization", "Bearer " <> support.access_token)
  |> support.send(ctx, _)
}

fn reorder(ctx: Context, id: String, sequences: List(Int)) -> #(Int, String) {
  simulate.request(Put, path(id) <> "/queue")
  |> simulate.header("authorization", "Bearer " <> support.access_token)
  |> simulate.json_body(
    json.object([#("sequences", json.array(sequences, json.int))]),
  )
  |> support.send(ctx, _)
}

fn poll(ctx: Context, turn: Turn) -> List(Int) {
  let assert #(200, body) =
    support.call(ctx, turn, turn.token, "steering", "poll", [])
  let assert Ok(ids) =
    json.parse(
      body,
      decode.at(["messages"], decode.list(decode.at(["sequence"], decode.int))),
    )
  ids
}

fn states(ctx: Context, id: String) -> List(#(Bool, Bool, Option(Bool))) {
  let message = {
    use waiting <- decode.field("waiting", decode.bool)
    use cancelled <- decode.field("cancelled", decode.bool)
    use read <- decode.field("correction_read", decode.optional(decode.bool))
    decode.success(#(waiting, cancelled, read))
  }
  let assert #(200, body) = support.read(ctx, id)
  let assert Ok(messages) =
    json.parse(body, decode.at(["messages"], decode.list(message)))
  messages
}

const taken = #(409, "{\"error\":\"message_taken\"}")

pub fn withdrawing_before_the_poll_allows_completion_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  support.drain(ctx)
  let id = support.fresh("session")
  let turn = support.claimed(ctx, id)
  send(ctx, id, "withdraw")
  assert states(ctx, id) == [#(False, False, None), #(True, False, Some(False))]
  assert cancel(ctx, id, "2") == #(200, "{}")
  assert states(ctx, id) == [#(False, False, None), #(False, True, None)]
  assert cancel(ctx, id, "2").0 == 200
  assert cancel(ctx, id, "1") == taken
  assert cancel(ctx, id, "9") == #(404, "{\"error\":\"unknown_message\"}")
  assert poll(ctx, turn) == []
  assert sessions.complete_turn(ctx.turns, turn.id, 1, "done", "")
    == Ok(sessions.Completed)
}

pub fn only_offered_messages_are_protected_until_recorded_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  support.drain(ctx)
  let id = support.fresh("session")
  let turn = support.claimed(ctx, id)
  send(ctx, id, "first")
  send(ctx, id, "second")
  assert reorder(ctx, id, [2]).0 == 422
  assert reorder(ctx, id, [2, 2]).0 == 422
  assert reorder(ctx, id, [2, 9]).0 == 404
  assert reorder(ctx, id, [3, 2]) == #(200, "{}")
  assert poll(ctx, turn) == [3, 2]
  let assert [_, #(False, False, Some(False)), #(False, False, Some(False))] =
    states(ctx, id)
  assert cancel(ctx, id, "2") == taken
  assert reorder(ctx, id, [2, 3]) == taken
  send(ctx, id, "late")
  assert cancel(ctx, id, "4").0 == 200
  let event = fn(sequence, text) {
    json.object([
      #("kind", json.string("user")),
      #("sequence", json.int(sequence)),
      #("text", json.string(text)),
    ])
  }
  let batch = [
    #(
      "events",
      json.preprocessed_array([event(3, "second"), event(2, "first")]),
    ),
  ]
  let record = fn() {
    support.call(ctx, turn, turn.token, "events", "record", batch)
  }
  assert record().0 == 200
  assert record().0 == 200
  assert poll(ctx, turn) == []
  assert cancel(ctx, id, "3") == taken
  assert sessions.complete_turn(ctx.turns, turn.id, 1, "done", "")
    == Ok(sessions.Completed)
  send(ctx, id, "next")
  let #(_, body) = support.claim_until(ctx, "next", 100)
  let assert Ok(past) =
    sessions.prior_exchanges(db, support.text_of(body, "turn_id"))
  assert past.exchanges == [#(1, ["Compare " <> id, "second", "first"], "done")]
}
