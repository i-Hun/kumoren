//// The `skills` tool of the personal agent: what it sends to the hub and what
//// the model reads.

import agent_loop
import engine/fake_hub
import engine/fake_sandbox
import engine/hub_client.{type Call}
import engine/launcher
import engine/model_profile.{Free, Guided}
import engine/personal_script
import engine/turn
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/list
import gleam/string

/// The content of the last message of a model request.
fn last_message(call: Call) -> String {
  let assert Ok(input) =
    json.parse(call.body, decode.at(["input"], decode.string))
  let content = decode.at(["content"], decode.string)
  let assert Ok(messages) =
    json.parse(input, decode.at(["messages"], decode.list(content)))
  let assert Ok(last) = list.last(messages)
  last
}

/// The model asks once and then answers. Gives the requests to the hub and
/// what the model read.
fn ask(
  profile: model_profile.ModelProfile,
  arguments: List(#(String, String)),
  answer: fake_hub.Reply,
) -> #(List(Call), List(Call)) {
  let seen = process.new_subject()
  let models = process.new_subject()
  let requests = process.new_subject()
  let fake =
    fake_sandbox.start(in: launcher.Running, seen:, answer: fn(_) {
      fake_sandbox.printed("")
    })
  let send =
    personal_script.hub(
      seen,
      model: fn(call) {
        process.send(models, call)
        case call.key {
          "model-1" -> personal_script.asks("skills", arguments)
          _ -> personal_script.says("text")
        }
      },
      renew: fn() { personal_script.renewed },
    )
  let send = fn(call: Call) {
    case fake_hub.action(call) {
      "skills" -> {
        process.send(requests, call)
        answer
      }
      _ -> send(call)
    }
  }
  let end =
    turn.run_with(
      send,
      fn(_) { fake.launcher },
      hub_client.Turn(..personal_script.claimed, profile:),
      model_pause_ms: 0,
      stop_limit_ms: 5000,
      steer_policy: agent_loop.skip_batches,
      draining: fn() { False },
    )
  assert end == turn.Answered
  #(personal_script.received(requests), personal_script.received(models))
}

pub fn both_profiles_offer_the_skills_and_send_a_call_to_the_hub_test() -> Nil {
  use profile <- list.each([Free, Guided])
  let arguments = [
    #("action", "read"),
    #("scope", "company"),
    #("name", "invoices"),
  ]
  let answer = Ok(#(200, "{\"content\":\"Read the table.\"}"))
  let #(requests, models) = ask(profile, arguments, answer)
  let assert [request] = requests
  assert request.path == "/internal/v1/turns/t1/skills"
  assert request.body
    == "{\"action\":\"read\",\"scope\":\"company\",\"name\":\"invoices\"}"
  assert string.starts_with(request.key, "skills-")
  let assert [first, second] = models
  assert string.contains(first.body, "\\\"name\\\":\\\"skills\\\"")
  assert last_message(second) == "Read the table."
}

pub fn a_suggestion_sends_its_fields_to_the_hub_test() -> Nil {
  let arguments = [
    #("action", "suggest"),
    #("name", "invoices"),
    #("description", "How invoices are read."),
    #("instructions", "Read the table."),
  ]
  let answer = Ok(#(200, "{\"content\":\"Shown.\"}"))
  let #(requests, _) = ask(Guided, arguments, answer)
  let assert [request] = requests
  assert request.body
    == "{\"action\":\"suggest\",\"name\":\"invoices\",\"description\":\"How invoices are read.\",\"instructions\":\"Read the table.\"}"
}

pub fn a_refusal_is_read_by_the_model_test() -> Nil {
  let answer = Ok(#(404, "{\"error\":\"unknown_skill\"}"))
  let #(_, models) = ask(Guided, [#("action", "list")], answer)
  let assert [_, second] = models
  assert last_message(second) == "error: unknown_skill"
}
