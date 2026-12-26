//// Synthetic inputs. Only refresh_replay writes the expected traces.

import agent_loop
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{Some}
import gleam/string
import history
import hub/history_wire
import hub/replay
import sessions
import simplifile

pub type Example {
  Success
  ToolError
  Interrupted
}

pub const done = sessions.Done("{\"text\":\"done\"}", "")

pub fn path(example: Example) -> String {
  let name = case example {
    Success -> "success"
    ToolError -> "tool-error"
    Interrupted -> "interrupted"
  }
  "../../test/replay/" <> name <> ".jsonl"
}

const opening =
  "v1:{\"kind\":\"opening\",\"profile\":\"personal\",\"reports\":[],\"model\":\"synthetic-model\",\"request_limit\":3,\"context_window\":0,\"max_output_tokens\":0,\"tools\":[{\"name\":\"read\",\"description\":\"Read\",\"parameters\":\"{}\",\"exclusive\":false}]}"

const first =
  "v1:{\"kind\":\"completion\",\"number\":1,\"max_output_tokens\":0,\"finish\":\"tool_use\"}"

const marks = "v1:{\"kind\":\"record\"}"

const last =
  "v1:{\"kind\":\"completion\",\"number\":2,\"max_output_tokens\":0,\"finish\":\"stop\"}"

fn metadata(example: Example) -> List(String) {
  let outcome = case example {
    ToolError -> "errored"
    Success | Interrupted -> "returned"
  }
  let reports =
    "v1:{\"kind\":\"reports\",\"reports\":[{\"call_id\":\"a\",\"outcome\":\"returned\"},{\"call_id\":\"a_dup1\",\"outcome\":\""
    <> outcome
    <> "\"}]}"
  case example {
    Interrupted -> [opening, first, marks]
    Success | ToolError -> [opening, first, marks, reports, last]
  }
}

fn calls() -> List(agent_loop.ToolCall) {
  [
    agent_loop.tool_call(id: "a", name: "read", arguments: "{}"),
    agent_loop.tool_call(id: "a", name: "read", arguments: "{\"x\":2}"),
  ]
}

fn call_json(call: agent_loop.ToolCall) -> json.Json {
  json.object([
    #("id", json.string(call.id)),
    #("name", json.string(call.name)),
    #("arguments", json.string(call.arguments)),
  ])
}

fn reply(
  number: Int,
  text: String,
  reasoning: String,
  calls: List(agent_loop.ToolCall),
) -> replay.Reply {
  let output =
    json.object([
      #("content", json.string(text)),
      #("reasoning", json.string(reasoning)),
      #("tool_calls", json.array(calls, call_json)),
    ])
  replay.Reply(
    "test/model-" <> int.to_string(number),
    "synthetic-model",
    json.to_string(output),
  )
}

pub fn fixture(example: Example) -> #(List(history.Batch), List(replay.Reply)) {
  let assert Ok(expected) = simplifile.read(path(example))
  let events =
    string.split(expected, "\n")
    |> list.filter(string.starts_with(_, "["))
    |> list.map(fn(line) {
      let assert Ok(batch) =
        json.parse(line, decode.list(history_wire.event_decoder()))
      batch
    })
  let assert Ok(pairs) = list.strict_zip(metadata(example), events)
  let batches = list.map(pairs, fn(pair) { history.Batch(pair.0, pair.1) })
  let first = reply(1, "", "look", calls())
  let replies = case example {
    Interrupted -> [first]
    Success | ToolError -> [first, reply(2, "done", "", [])]
  }
  #(batches, replies)
}

pub fn event(entry: agent_loop.TurnEntry) -> history.Event {
  let message = agent_loop.read_message(
    _,
    system: history.System,
    user: history.User,
    assistant: fn(text, reasoning, calls) {
      history.ModelReply(
        text,
        reasoning,
        list.map(calls, fn(call) {
          history.ToolCall(call.id, call.name, call.arguments)
        }),
      )
    },
    tool_result: history.ToolResult,
  )
  agent_loop.read_entry(
    entry,
    said: fn(said) { history.Said(message(said)) },
    dispatched: history.CallStarted,
    held: history.CallHeld,
  )
}

/// A script independent of the reader. A line beginning with [ is an atomic
/// journal write; the other lines pin the actual requests, batches and end.
pub fn trace(example: Example) -> String {
  let lines = process.new_subject()
  let emit = fn(line) { process.send(lines, line) }
  let save = fn(entries) {
    list.map(entries, fn(entry) { history.Recorded(0, event(entry)) })
    |> history_wire.journal
    |> json.to_string
    |> emit
  }
  let initial = [
    agent_loop.said(agent_loop.system_message("rules")),
    agent_loop.said(agent_loop.user_message("task")),
  ]
  save(initial)
  let ports =
    agent_loop.turn_ports(
      complete: fn(request) {
        emit(
          "{\"request\":"
          <> int.to_string(request.number)
          <> ",\"messages\":"
          <> agent_loop.messages_json(request.messages)
          <> "}",
        )
        case request.number {
          1 ->
            Ok(agent_loop.completion("", "look", calls(), agent_loop.tool_use))
          _ -> Ok(agent_loop.completion("done", "", [], agent_loop.stopped))
        }
      },
      execute: fn(batch) {
        emit(
          json.to_string(
            json.object([#("dispatch", json.array(batch, call_json))]),
          ),
        )
        case example {
          Interrupted -> []
          Success -> [
            agent_loop.returned("a", "one"),
            agent_loop.returned("a_dup1", "two"),
          ]
          ToolError -> [
            agent_loop.returned("a", "one"),
            agent_loop.errored("a_dup1", "denied"),
          ]
        }
      },
      record: fn(position, entries, _corrections) {
        case example == Interrupted && position == 5 {
          True -> Error(agent_loop.denied("turn_stopped"))
          False -> Ok(save(entries))
        }
      },
      control: agent_loop.continue_turn,
      steering: fn() { Ok([]) },
      steer_policy: agent_loop.skip_batches,
    )
  let config =
    agent_loop.turn_config(
      tools: [agent_loop.shared_tool("read", "Read", json.object([]))],
      request_limit: 3,
      context_window: 0,
      max_output_tokens: 0,
    )
  let actual = agent_loop.run_turn(ports, config, initial)
  case actual.end {
    agent_loop.TurnFinished("done") -> emit("{\"end\":\"done\"}")
    agent_loop.TurnJournalLost(error) -> {
      assert agent_loop.denied_code(error) == Some("turn_stopped")
      emit("{\"end\":\"interrupted\"}")
    }
    agent_loop.TurnFinished(_)
    | agent_loop.TurnStopped
    | agent_loop.TurnPaused
    | agent_loop.TurnWaitingForHuman
    | agent_loop.TurnBudgetExhausted(_)
    | agent_loop.TurnRequestLimitReached
    | agent_loop.TurnContextTooLarge
    | agent_loop.TurnOutputLimitReached
    | agent_loop.TurnModelUnavailable
    | agent_loop.TurnModelDenied(_) -> panic as "unexpected synthetic outcome"
  }
  string.join(drain(lines), "\n") <> "\n"
}

fn drain(lines: process.Subject(String)) -> List(String) {
  case process.receive(lines, within: 0) {
    Ok(line) -> [line, ..drain(lines)]
    Error(Nil) -> []
  }
}
