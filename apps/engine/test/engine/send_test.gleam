//// The `send` tool in a turn: the engine asks the hub, puts a waiting turn
//// down and takes it up again. A fake hub.

import engine/fake_hub.{type Hub}
import engine/hub_client.{type Call}
import engine/model_profile
import engine/turn
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/option.{None}
import gleam/string

const claimed =
  hub_client.Turn(
    check: None,
    script: None,
    own_instructions: "",
    vision: hub_client.TextOnly,
    agent: None,
    id: "t1",
    token: "turn-token",
    model: "m",
    reports: ["a", "b"],
    claim_seconds: 900,
    question: "Compare",
    tools: ["atlas.read", "send"],
    sandbox: None,
    profile: model_profile.Guided,
  )

const released = Ok(#(200, "{\"state\":\"released\"}"))

const waiting = Ok(#(200, "{\"state\":\"waiting\"}"))

fn reply(text: String, calls: List(json.Json)) -> fake_hub.Reply {
  let output =
    json.object([
      #("content", json.string(text)),
      #("tool_calls", json.preprocessed_array(calls)),
    ])
    |> json.to_string
  Ok(#(200, json.to_string(json.object([#("output", json.string(output))]))))
}

fn send_reply() -> fake_hub.Reply {
  reply("", [
    json.object([
      #("id", json.string("c1")),
      #("name", json.string("send")),
      #("arguments", json.string("{\"text\":\"hi\"}")),
    ]),
  ])
}

/// The first model request asks for a send; a later one ends the turn.
fn hub(send: fn() -> fake_hub.Reply, wait: fake_hub.Reply) -> Hub {
  fake_hub.start(fn(action, call: Call) {
    case action, call.key {
      "model-calls", "model-1" -> send_reply()
      "model-calls", _ -> reply("finished", [])
      "send", _ -> send()
      "wait", _ -> wait
      "finish", _ | "stopped", _ | "fail", _ -> Ok(#(200, "{}"))
      _, _ -> fake_hub.no_reply
    }
  })
}

fn asked(hub: Hub, action: String) -> List(Call) {
  list.filter(hub.calls(), fn(call) { fake_hub.action(call) == action })
}

fn journal(hub: Hub) -> String {
  asked(hub, "events")
  |> list.map(fn(call) { call.body })
  |> string.concat
}

fn marks(hub: Hub, kind: String) -> Int {
  list.length(string.split(journal(hub), "{\"kind\":\"" <> kind <> "\"")) - 1
}

pub fn a_call_that_waits_puts_the_turn_down_test() -> Nil {
  let hub = hub(fn() { waiting }, released)
  assert fake_hub.run(hub.send, claimed) == turn.Waiting
  let assert [sent] = asked(hub, "send")
  assert string.contains(sent.body, "\"call_id\":\"c1\"")
  assert string.contains(sent.body, "\"tool\":\"send\"")
  assert list.length(asked(hub, "wait")) == 1
  assert list.length(asked(hub, "model-calls")) == 1
  assert marks(hub, "held") == 1
  assert marks(hub, "tool_result") == 0
  process.kill(hub.pid)
}

pub fn the_next_engine_runs_the_held_call_test() -> Nil {
  let numbers = fake_hub.counter()
  let hub =
    hub(
      fn() {
        case numbers() {
          1 -> waiting
          _ -> Ok(#(200, "{\"state\":\"done\",\"content\":\"delivered\"}"))
        }
      },
      released,
    )
  assert fake_hub.run(hub.send, claimed) == turn.Waiting
  // The answer of this agent needs both reports, which nobody read.
  assert fake_hub.run(hub.send, claimed) == turn.Failed("reports_not_read")
  let assert [first, second] = asked(hub, "send")
  assert first.key == second.key
  assert string.contains(journal(hub), "delivered")
  assert marks(hub, "started") == 2
  process.kill(hub.pid)
}

pub fn a_started_call_is_looked_up_without_a_second_mark_test() -> Nil {
  let gate = process.new_subject()
  let hub =
    hub(
      fn() { Ok(#(200, "{\"state\":\"done\",\"content\":\"delivered\"}")) },
      released,
    )
  // The first engine dies while the hub serves its call.
  let dying = fn(call: Call) {
    case fake_hub.action(call) {
      "send" -> {
        process.send(gate, Nil)
        process.sleep_forever()
        fake_hub.no_reply
      }
      _ -> hub.send(call)
    }
  }
  let engine =
    process.spawn_unlinked(fn() {
      let _ = fake_hub.run(dying, claimed)
      Nil
    })
  let assert Ok(Nil) = process.receive(gate, 5000)
  process.kill(engine)
  let _ = fake_hub.run(hub.send, claimed)
  assert string.contains(journal(hub), "delivered")
  assert marks(hub, "started") == 1
  process.kill(hub.pid)
}

pub fn stop_racing_the_wait_still_ends_the_turn_test() -> Nil {
  let hub = hub(fn() { waiting }, Ok(#(409, "{\"error\":\"turn_stopped\"}")))
  assert fake_hub.run(hub.send, claimed) == turn.Stopped
  assert list.length(asked(hub, "stopped")) == 1
  process.kill(hub.pid)
}

pub fn the_tool_is_there_only_when_the_claim_lists_it_test() -> Nil {
  let hub = hub(fn() { waiting }, released)
  let claimed = hub_client.Turn(..claimed, tools: ["atlas.read"])
  let _ = fake_hub.run(hub.send, claimed)
  assert asked(hub, "send") == []
  assert string.contains(journal(hub), "unknown tool")
  process.kill(hub.pid)
}

pub fn a_hub_that_does_not_answer_leaves_the_outcome_unknown_test() -> Nil {
  let hub = hub(fn() { fake_hub.no_reply }, released)
  // The hub is asked again for as long as a lease lasts.
  let claimed = hub_client.Turn(..claimed, claim_seconds: 3)
  let _ = fake_hub.run(hub.send, claimed)
  assert string.contains(journal(hub), "outcome unknown")
  process.kill(hub.pid)
}

/// The reply holds two sends. What became of the first is not known, so the
/// person is not asked about the second.
pub fn an_unknown_outcome_stops_the_calls_after_it_test() -> Nil {
  let call = fn(id) {
    json.object([
      #("id", json.string(id)),
      #("name", json.string("send")),
      #("arguments", json.string("{\"text\":\"hi\"}")),
    ])
  }
  let hub =
    fake_hub.start(fn(action, made: Call) {
      case action, made.key {
        "model-calls", "model-1" -> reply("", [call("c1"), call("c2")])
        "model-calls", _ -> reply("finished", [])
        "send", _ ->
          Ok(#(200, "{\"state\":\"unknown\",\"content\":\"outcome unknown\"}"))
        "finish", _ | "stopped", _ | "fail", _ -> Ok(#(200, "{}"))
        _, _ -> fake_hub.no_reply
      }
    })
  let _ = fake_hub.run(hub.send, claimed)
  assert list.length(asked(hub, "send")) == 1
  assert string.contains(journal(hub), "Not run:")
  process.kill(hub.pid)
}

fn call_reply(name: String, arguments: String) -> fake_hub.Reply {
  reply("", [
    json.object([
      #("id", json.string("c1")),
      #("name", json.string(name)),
      #("arguments", json.string(arguments)),
    ]),
  ])
}

pub fn tools_of_servers_go_to_the_hub_as_the_model_wrote_them_test() -> Nil {
  let arguments = "{\"tool\":\"crm/drop\",\"arguments\":{\"id\":7}}"
  use name <- list.each([
    "ask", "split_task", "find_tools", "describe_tool", "call_tool",
  ])
  let hub =
    fake_hub.start(fn(action, call: Call) {
      case action, call.key {
        "model-calls", "model-1" -> call_reply(name, arguments)
        "model-calls", _ -> reply("finished", [])
        "send", _ -> Ok(#(200, "{\"state\":\"done\",\"content\":\"dropped\"}"))
        "finish", _ | "fail", _ -> Ok(#(200, "{}"))
        _, _ -> fake_hub.no_reply
      }
    })
  let turn = hub_client.Turn(..claimed, tools: ["atlas.read", name])
  let _ = fake_hub.run(hub.send, turn)
  let assert [sent] = asked(hub, "send")
  assert string.contains(sent.body, "\"tool\":\"" <> name <> "\"")
  assert string.contains(sent.body, json.to_string(json.string(arguments)))
  assert string.contains(journal(hub), "dropped")
  // The model sees the tools that the turn has, and no other.
  let assert [asked, ..] = asked(hub, "model-calls")
  assert string.contains(asked.body, name)
  assert !string.contains(asked.body, "Send a text to the outside")
  process.kill(hub.pid)
}

pub fn wake_is_recorded_and_sent_to_the_hub_without_waiting_test() -> Nil {
  let arguments = "{\"process\":7}"
  let hub =
    fake_hub.start(fn(action, call: Call) {
      case action, call.key {
        "model-calls", "model-1" -> call_reply("wake", arguments)
        "model-calls", _ -> reply("finished", [])
        "send", _ -> Ok(#(200, "{\"state\":\"done\",\"content\":\"set\"}"))
        "finish", _ | "fail", _ -> Ok(#(200, "{}"))
        _, _ -> fake_hub.no_reply
      }
    })
  let turn = hub_client.Turn(..claimed, tools: ["wake"], reports: [])
  let _ = fake_hub.run(hub.send, turn)
  let assert [sent] = asked(hub, "send")
  assert string.contains(sent.body, "\"tool\":\"wake\"")
  assert string.contains(sent.body, json.to_string(json.string(arguments)))
  assert marks(hub, "started") == 1
  assert asked(hub, "wait") == []
  let assert [request, ..] = asked(hub, "model-calls")
  assert string.contains(request.body, "24 hours")
  assert string.contains(request.body, "\\\"required\\\":[\\\"process\\\"]")
  process.kill(hub.pid)
}

pub fn a_tool_that_the_turn_does_not_have_stays_here_test() -> Nil {
  let hub = hub(fn() { waiting }, released)
  let turn = hub_client.Turn(..claimed, tools: ["atlas.read"])
  let _ = fake_hub.run(hub.send, turn)
  assert asked(hub, "send") == []
  process.kill(hub.pid)
}

pub fn the_model_may_split_only_in_parts_of_a_set_shape_test() -> Nil {
  let hub = hub(fn() { waiting }, released)
  let turn = hub_client.Turn(..claimed, tools: ["split_task"])
  let _ = fake_hub.run(hub.send, turn)
  let assert [asked, ..] = asked(hub, "model-calls")
  list.each(
    [
      "independent", "only their title and instructions", "data", "parts",
      "instructions", "wait_minutes", "minItems", "maxItems",
      "additionalProperties",
    ],
    fn(word) {
      assert string.contains(asked.body, word)
    },
  )
}
