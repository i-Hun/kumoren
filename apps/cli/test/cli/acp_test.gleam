//// The client as an agent of an editor: the lines of the protocol, and a prompt
//// with an approval against a stand-in for the hub.

import cli/acp_turn
import cli/acp_wire
import cli/command
import cli/follow
import cli/hub.{Hub}
import gleam/bit_array
import gleam/bytes_tree
import gleam/dynamic
import gleam/erlang/process.{type Subject}
import gleam/http.{Get, Post}
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import mist.{type Connection, type ResponseData}

pub fn the_lines_of_the_editor_are_read_test() -> Nil {
  let assert acp_wire.Asked(id, "session/prompt", params) =
    acp_wire.read(
      "{\"jsonrpc\":\"2.0\",\"id\":\"7\",\"method\":\"session/prompt\",\"params\":{\"sessionId\":\"s\",\"prompt\":[{\"type\":\"text\",\"text\":\"Read it\"},{\"type\":\"resource\",\"resource\":{\"uri\":\"file:///a\",\"text\":\"x = 1\"}},{\"type\":\"resource_link\",\"name\":\"b\",\"uri\":\"file:///b\"}]}}",
    )
  assert json.to_string(id) == "\"7\""
  assert acp_wire.session(params) == Some("s")
  assert acp_wire.prompt(params)
    == Ok("Read it\n\nFile file:///a:\n```\nx = 1\n```\n\nLink: b file:///b")

  let assert acp_wire.Told("session/cancel", _) =
    acp_wire.read("{\"method\":\"session/cancel\",\"params\":{}}")
  let assert acp_wire.Answered(3, result) =
    acp_wire.read(
      "{\"id\":3,\"result\":{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"allow_once\"}}}",
    )
  assert acp_wire.chosen(result) == Some(acp_wire.allow)
  assert acp_wire.chosen(dynamic.nil()) == None
  assert acp_wire.read("nonsense") == acp_wire.Unreadable
}

pub fn a_prompt_of_pictures_or_nothing_is_not_taken_test() -> Nil {
  let params = fn(line) {
    let assert acp_wire.Told(_, params) =
      acp_wire.read("{\"method\":\"m\",\"params\":" <> line <> "}")
    params
  }
  assert acp_wire.prompt(params("{\"prompt\":[{\"type\":\"image\"}]}"))
    == Error(acp_wire.NotText)
  assert acp_wire.prompt(params(
      "{\"prompt\":[{\"type\":\"text\",\"text\":\" \"}]}",
    ))
    == Error(acp_wire.Empty)
}

const cost =
  "\"cost\":{\"settled_micro\":0,\"held_micro\":0},\"models\":[],\"steps\":[]"

fn conversation(turn: String) -> String {
  "{\"session_id\":\"c\",\"agent\":null,\"messages\":[{\"sequence\":1,\"text\":\"Hi\",\"correction_read\":null,\"turn\":{\"turn_id\":\"u1\","
  <> cost
  <> ","
  <> turn
  <> "}}],\"cost\":{\"settled_micro\":0,\"held_micro\":0}}"
}

const card =
  "\"state\":\"waiting\",\"approval\":{\"id\":\"a1\",\"tool\":\"send\",\"arguments\":\"{}\",\"action_digest\":\"d1\",\"expires_at\":\"t\",\"earlier_outcome_unknown\":false}"

const question =
  "\"state\":\"waiting\",\"question\":{\"id\":\"q1\",\"text\":\"Which one?\",\"options\":[\"a\",\"b\"],\"default\":\"a\",\"expires_at\":\"t\"}"

const done =
  "\"state\":\"done\",\"answer\":\"{\\\"text\\\":\\\"Sent it.\\\"}\",\"private_draft\":\"\""

const stopped = "\"state\":\"stopped\""

/// What the hub keeps: the state of its one turn and what it was told.
type Told {
  Read(Subject(String))
  Became(String)
  Wrote(path: String, body: String)
  Written(Subject(List(#(String, String))))
}

fn memory(turn: String) -> Subject(Told) {
  let ready = process.new_subject()
  process.spawn(fn() {
    let inbox = process.new_subject()
    process.send(ready, inbox)
    remember(inbox, turn, [])
  })
  let assert Ok(inbox) = process.receive(ready, 5000)
  inbox
}

fn remember(
  inbox: Subject(Told),
  turn: String,
  written: List(#(String, String)),
) -> Nil {
  case process.receive_forever(inbox) {
    Read(to) -> {
      process.send(to, turn)
      remember(inbox, turn, written)
    }
    Became(turn) -> remember(inbox, turn, written)
    Wrote(path, body) -> remember(inbox, turn, [#(path, body), ..written])
    Written(to) -> {
      process.send(to, list.reverse(written))
      remember(inbox, turn, written)
    }
  }
}

/// A yes lets the turn end; a stop stops it.
fn serve(state: Subject(Told)) -> String {
  let port = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(request) { answer(request, state) })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(at, _, _) { process.send(port, at) })
    |> mist.start
  let assert Ok(at) = process.receive(port, 5000)
  "http://127.0.0.1:" <> int.to_string(at)
}

fn answer(
  request: Request(Connection),
  state: Subject(Told),
) -> Response(ResponseData) {
  let assert Ok(read) = mist.read_body(request, 10_000)
  let assert Ok(body) = bit_array.to_string(read.body)
  case request.method, list.reverse(request.path_segments(request)) {
    Get, ["events", ..] ->
      reply(200, "data: {\"sequence\":1,\"kind\":\"turn.done\"}\n\n")
    Get, _ -> {
      let turn = process.call(state, 5000, Read)
      reply(200, conversation(turn))
    }
    Post, last -> {
      process.send(state, Wrote(request.path, body))
      case last {
        ["messages", ..] -> reply(202, "{\"sequence\":1,\"replayed\":false}")
        ["stop", ..] -> {
          process.send(state, Became(stopped))
          reply(200, "{\"state\":\"stopped\"}")
        }
        _ -> {
          process.send(state, Became(done))
          reply(200, "{\"state\":\"approved\",\"replayed\":false}")
        }
      }
    }
    _, _ -> reply(404, "{\"error\":\"not_found\"}")
  }
}

fn reply(status: Int, body: String) -> Response(ResponseData) {
  response.new(status)
  |> response.set_body(mist.Bytes(bytes_tree.from_string(body)))
}

/// Runs one prompt. The editor answers a request of permission with `choice`.
fn run(
  server: String,
  text: String,
  paused: option.Option(follow.Watch),
  choice: acp_turn.Signal,
) -> #(acp_turn.Ended, List(acp_wire.Update), Int) {
  let signals = process.new_subject()
  let updates = process.new_subject()
  let asked = process.new_subject()
  let prompt =
    acp_turn.Prompt(
      hub: Hub(server, hub.Bearer("t")),
      place: command.Place(None, "c"),
      model: Some("m"),
      tell: fn(update) { process.send(updates, update) },
      ask: fn(card) {
        process.send(asked, card)
        process.send(signals, choice)
      },
      signals:,
      cancelled: process.new_subject(),
    )
  let ended = acp_turn.run(prompt, text, paused)
  #(ended, all(updates, []), list.length(all(asked, [])))
}

fn all(from: Subject(a), found: List(a)) -> List(a) {
  case process.receive(from, 0) {
    Ok(one) -> all(from, [one, ..found])
    Error(Nil) -> list.reverse(found)
  }
}

pub fn a_prompt_runs_with_an_approval_test() -> Nil {
  let state = memory(card)
  let #(ended, updates, asked) =
    run(serve(state), "Send it", None, acp_turn.Chose(Some(acp_wire.allow)))
  assert asked == 1
  assert ended == acp_turn.Ended(Ok(acp_wire.EndTurn), None)
  assert updates
    == [
      acp_wire.CallState("a1", acp_wire.Running),
      acp_wire.Text("Sent it."),
      acp_wire.CallState("a1", acp_wire.Completed),
    ]
  let assert [
    #("/api/v1/sessions/c/messages", sent),
    #("/api/v1/sessions/c/turns/u1/approvals/a1", decision),
  ] = process.call(state, 5000, Written)
  assert sent == "{\"text\":\"Send it\",\"model\":\"m\"}"
  assert decision == "{\"decision\":\"approve\",\"action_digest\":\"d1\"}"
}

pub fn only_the_offered_yes_approves_test() -> Nil {
  let state = memory(card)
  let #(_, updates, _) =
    run(serve(state), "Send it", None, acp_turn.Chose(Some("allow_always")))
  assert list.contains(updates, acp_wire.CallState("a1", acp_wire.Refused))
  let assert [_, #(_, decision)] = process.call(state, 5000, Written)
  assert string.contains(decision, "\"deny\"")
}

pub fn a_cancel_stops_the_turn_that_waits_test() -> Nil {
  let state = memory(card)
  let #(ended, _, _) = run(serve(state), "Send it", None, acp_turn.Cancel)
  assert ended == acp_turn.Ended(Ok(acp_wire.Cancelled), None)
  let assert [_, #("/api/v1/sessions/c/turns/u1/stop", _)] =
    process.call(state, 5000, Written)
  Nil
}

pub fn a_question_is_answered_by_the_next_prompt_test() -> Nil {
  let state = memory(question)
  let server = serve(state)
  let #(ended, updates, _) = run(server, "Do it", None, acp_turn.Chose(None))
  // The turn waited already, so the text is its answer.
  let assert acp_turn.Ended(Ok(acp_wire.EndTurn), None) = ended
  let assert [#("/api/v1/sessions/c/turns/u1/questions/q1", body)] =
    process.call(state, 5000, Written)
  assert body == "{\"answer\":\"Do it\"}"
  assert list.contains(updates, acp_wire.Text("Sent it."))
}

pub fn the_answer_of_the_protocol_names_the_stop_reason_test() -> Nil {
  let line = acp_wire.answer(json.int(1), acp_wire.stopped(acp_wire.Cancelled))
  assert line
    == "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"stopReason\":\"cancelled\"}}"
}
