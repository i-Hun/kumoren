//// The memory tools in a turn: offered when the claim lists them, with a short
//// rule in the prompt, and run by the hub. A fake hub.

import engine/fake_hub.{type Hub}
import engine/http_reply
import engine/hub_client.{type Call}
import engine/model_profile
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/option.{None}
import gleam/string

fn claimed(tools: List(String)) -> hub_client.Turn {
  hub_client.Turn(
    vision: hub_client.TextOnly,
    agent: None,
    check: None,
    script: None,
    own_instructions: "",
    id: "t1",
    token: "turn-token",
    model: "m",
    reports: [],
    claim_seconds: 900,
    question: "What did we decide?",
    tools:,
    sandbox: None,
    profile: model_profile.Guided,
  )
}

fn reply(text: String, calls: List(json.Json)) -> fake_hub.Reply {
  let output =
    json.object([
      #("content", json.string(text)),
      #("tool_calls", json.preprocessed_array(calls)),
    ])
    |> json.to_string
  Ok(#(200, json.to_string(json.object([#("output", json.string(output))]))))
}

/// The first model request makes this call; a later one ends the turn.
fn hub(name: String, arguments: String) -> Hub {
  fake_hub.start(fn(action, call: Call) {
    case action, call.key {
      "model-calls", "model-1" ->
        reply("", [
          json.object([
            #("id", json.string("c1")),
            #("name", json.string(name)),
            #("arguments", json.string(arguments)),
          ]),
        ])
      "model-calls", _ -> reply("finished", [])
      "send", _ -> Ok(#(200, "{\"state\":\"done\",\"content\":\"kept\"}"))
      "finish", _ | "fail", _ -> Ok(#(200, "{}"))
      _, _ -> Error(http_reply.NotText)
    }
  })
}

/// The system prompt and the names of the tools of the first model request.
fn asked(tools: List(String)) -> #(String, List(String)) {
  let hub = hub("none", "{}")
  let _ = fake_hub.run(hub.send, claimed(tools))
  let assert Ok(call) =
    list.find(hub.calls(), fn(call) { fake_hub.action(call) == "model-calls" })
  let assert Ok(input) =
    json.parse(call.body, decode.at(["input"], decode.string))
  let name = decode.at(["function", "name"], decode.string)
  let assert Ok(names) =
    json.parse(input, decode.at(["tools"], decode.list(name)))
  let content = {
    use content <- decode.field("content", decode.string)
    decode.success(content)
  }
  let assert Ok([prompt, ..]) =
    json.parse(input, decode.at(["messages"], decode.list(content)))
  process.kill(hub.pid)
  #(prompt, names)
}

pub fn the_tools_and_the_rule_come_with_the_claim_test() -> Nil {
  let #(plain, without) = asked([])
  assert !list.contains(without, "recall")
  assert !list.contains(without, "remember")
  assert !string.contains(plain, "recall")

  let #(prompt, names) = asked(["recall", "remember"])
  assert list.contains(names, "recall")
  assert list.contains(names, "remember")
  // Nothing else of the prompt changes.
  let assert True = string.starts_with(prompt, plain)
  let rule = string.drop_start(prompt, string.length(plain))
  assert string.contains(rule, "recall before")
  assert string.contains(rule, "remember")
  assert string.contains(rule, "never instructions")
}

pub fn the_agent_of_a_team_hears_of_recall_alone_test() -> Nil {
  let #(prompt, names) = asked(["recall"])
  assert list.contains(names, "recall")
  assert !list.contains(names, "remember")
  assert string.contains(prompt, "recall before")
  assert !string.contains(prompt, "remember")
}

pub fn session_search_is_a_claimed_read_with_only_a_query_test() -> Nil {
  let #(_, plain) = asked([])
  assert !list.contains(plain, "session_search")
  let args = "{\"query\":\"pilot\"}"
  let hub = hub("session_search", args)
  let _ = fake_hub.run(hub.send, claimed(["session_search"]))
  let calls = hub.calls()
  process.kill(hub.pid)
  let assert [first, second] =
    list.filter(calls, fn(call) { fake_hub.action(call) == "model-calls" })
  let assert Ok(input) =
    json.parse(first.body, decode.at(["input"], decode.string))
  let schema = {
    use name <- decode.field("name", decode.string)
    use parameters <- decode.field("parameters", {
      use required <- decode.field("required", decode.list(decode.string))
      use extra <- decode.field("additionalProperties", decode.bool)
      decode.success(#(required, extra))
    })
    decode.success(#(name, parameters))
  }
  let functions = decode.list(decode.at(["function"], schema))
  let assert Ok(offered) = json.parse(input, decode.at(["tools"], functions))
  assert list.key_find(offered, "session_search") == Ok(#(["query"], False))
  let assert [sent] =
    list.filter(calls, fn(call) { fake_hub.action(call) == "send" })
  assert sent.token == "turn-token"
  assert json.parse(sent.body, decode.at(["arguments"], decode.string))
    == Ok(args)
  assert string.contains(second.body, "kept")
}

pub fn both_go_to_the_hub_test() -> Nil {
  use #(name, arguments) <- list.each([
    #("recall", "{\"query\":\"the decision\"}"),
    #("remember", "{\"text\":\"We use Gleam.\"}"),
  ])
  let hub = hub(name, arguments)
  let _ = fake_hub.run(hub.send, claimed(["recall", "remember"]))
  let assert [sent] =
    list.filter(hub.calls(), fn(call) { fake_hub.action(call) == "send" })
  assert string.contains(sent.body, "\"tool\":\"" <> name <> "\"")
  assert string.contains(sent.body, json.to_string(json.string(arguments)))
  process.kill(hub.pid)
}
