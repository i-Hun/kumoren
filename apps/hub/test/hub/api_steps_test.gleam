//// What the conversation in the public API tells about the work of a turn: its
//// steps, the models that answered, and the agents that a person may ask.

import audit
import gleam/dict
import gleam/erlang/process
import gleam/http.{Get}
import gleam/json.{type Json}
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/api_session_support
import hub/company_people
import hub/context.{type Context}
import hub/openapi.{Operation}
import hub/openapi_calls
import hub/support.{type Turn}
import models
import people
import sessions

fn read(ctx: Context, session: String) -> String {
  let of = Operation(Get, "/api/v1/sessions/{name}")
  openapi_calls.expect(
    ctx,
    of,
    200,
    openapi_calls.get("/api/v1/sessions/" <> session),
  ).1
}

fn record(ctx: Context, turn: Turn, events: List(Json)) -> Nil {
  let body = [#("events", json.preprocessed_array(events))]
  let key = support.fresh("e")
  let assert #(200, _) =
    support.call(ctx, turn, turn.token, "events", key, body)
  Nil
}

fn event(kind: String, fields: List(#(String, Json))) -> Json {
  json.object([#("kind", json.string(kind)), ..fields])
}

fn reply(calls: List(#(String, String))) -> Json {
  let calls =
    json.array(calls, fn(call) {
      json.object([
        #("id", json.string(call.0)),
        #("name", json.string(call.1)),
        #("arguments", json.string("{}")),
      ])
    })
  event("assistant", [#("text", json.string("")), #("tool_calls", calls)])
}

fn started(id: String) -> Json {
  event("started", [#("call_id", json.string(id))])
}

fn result(id: String, content: String) -> Json {
  event("tool_result", [
    #("call_id", json.string(id)),
    #("content", json.string(content)),
  ])
}

fn model_call(ctx: Context, turn: Turn, key: String) -> Int {
  let body = support.model_body(support.model)
  support.call(ctx, turn, turn.token, "model-calls", key, body).0
}

fn stop(ctx: Context, session: String, turn: Turn) -> Nil {
  let assert Ok(_) =
    sessions.stop_turn(ctx.turns, session_id: session, turn_id: turn.id)
  let assert #(200, _) =
    support.call(ctx, turn, turn.token, "stopped", "stopped", [])
  Nil
}

fn steps(body: String) -> String {
  let assert Ok(#(_, rest)) = string.split_once(body, "\"steps\":[")
  let assert Ok(#(steps, _)) = string.split_once(rest, "}],")
  steps <> "}"
}

fn tool(name: String, outcome: String, result: String) -> String {
  "{\"kind\":\"tool_call\",\"name\":\""
  <> name
  <> "\",\"arguments\":\"{}\",\"outcome\":\""
  <> outcome
  <> "\",\"result\":"
  <> result
  <> "}"
}

fn model(outcome: String) -> String {
  "{\"kind\":\"model_call\",\"model\":\"synthetic-model\",\"outcome\":\""
  <> outcome
  <> "\"}"
}

pub fn the_api_tells_the_steps_and_models_of_a_turn_test() -> Nil {
  let provider =
    support.provider(process.new_subject(), support.model, fn() { Nil })
  use db <- support.with_database
  let ctx = support.hub(db, Some(provider))
  let session = support.fresh("s")
  let turn = support.claimed(ctx, session)
  let before = read(ctx, session)
  assert string.contains(before, "\"models\":[]")
  assert string.contains(before, "\"steps\":[]")

  assert model_call(ctx, turn, "model-1") == 200
  record(ctx, turn, [
    reply([#("c1", "<b>"), #("c2", "read_file"), #("c3", "third")]),
    started("c1"),
    result("c1", string.repeat("x", 2000) <> "tail"),
    started("c2"),
  ])
  let running = read(ctx, session)
  assert string.contains(running, "\"models\":[\"synthetic-model\"]")
  let long =
    "\"" <> string.repeat("x", 500) <> "… (cut: 500 of 2004 characters shown)\""
  let expected = fn(second, third) {
    string.join(
      [
        model("answered"),
        tool("<b>", "returned", long),
        tool("read_file", second, "null"),
        tool("third", third, "null"),
      ],
      ",",
    )
  }
  assert steps(running) == expected("started", "not_yet")
  stop(ctx, session, turn)
  assert steps(read(ctx, session)) == expected("unknown", "none")
}

pub fn a_model_call_without_an_answer_is_told_test() -> Nil {
  let lost =
    models.provider(fn(_) {
      Error(models.Interrupted(failure: models.Lost("timeout")))
    })
  use db <- support.with_database
  let ctx = support.hub(db, Some(lost))
  let session = support.fresh("s")
  let turn = support.claimed(ctx, session)
  assert model_call(ctx, turn, "model-1") == 502
  assert steps(read(ctx, session)) == model("not_yet")
  stop(ctx, session, turn)
  assert steps(read(ctx, session)) == model("unknown")
}

pub fn documents_and_decisions_are_told_test() -> Nil {
  use db <- support.with_database
  // Only the agent that compares reports reads documents.
  let ctx = support.hub(db, None) |> support.comparing
  let #(name, _) = support.document(ctx)
  let session = support.fresh("s")
  let turn = support.claimed(ctx, session)
  let document = support.tool_body("atlas.read", name)
  let assert #(200, _) =
    support.call(ctx, turn, turn.token, "tool-calls", "t", document)
  let kinds = ["requested", "approved", "denied", "used", "cancelled"]
  list.each(kinds, fn(kind) {
    let facts =
      dict.from_list([
        #("tool", audit.Code("send")),
        #("person", audit.Code("somebody")),
      ])
    let kind = "approval." <> kind
    let assert Ok(Nil) =
      audit.record(db, audit.Event(turn_id: turn.id, kind:, facts:))
  })
  let approval = fn(event) {
    "{\"kind\":\"approval\",\"event\":\""
    <> event
    <> "\",\"tool\":\"send\",\"person\":\"somebody\"}"
  }
  let told = steps(read(ctx, session))
  assert told
    == string.join(
      [
        "{\"kind\":\"document_read\",\"name\":\"" <> name <> "\"}",
        approval("asked"),
        ..list.map(list.drop(kinds, 1), approval)
      ],
      ",",
    )
  stop(ctx, session, turn)
}

pub fn the_api_tells_which_agents_a_person_may_ask_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let ctx = support.hub(db, None)
  let own = company_people.team_of(db, admin, people.local_user.id)
  let foreign =
    company_people.team_of(db, admin, company_people.someone(db, "Stranger").id)
  let of = Operation(Get, "/api/v1/agents")
  let told =
    openapi_calls.expect(ctx, of, 200, openapi_calls.get("/api/v1/agents")).1
  assert support.text_of(told, "model") == support.model
  assert support.text_of(told, "profile") == "free"
  assert string.contains(told, "\"" <> own <> "\"")
  assert !string.contains(told, foreign)
  let #(company, newcomer, _) = api_session_support.company(ctx, "Ada")
  let request = api_session_support.ask(newcomer, Get, "/api/v1/agents")
  assert string.ends_with(
    openapi_calls.expect(company, of, 200, request).1,
    "\"teams\":[],\"autonomy\":\"read\",\"mattermost\":false,\"company_sign_in\":true}",
  )
}

fn suggested(id: String, instructions: String) -> #(String, String, String) {
  let arguments =
    json.object([
      #("action", json.string("suggest")),
      #("name", json.string("invoices")),
      #("description", json.string("Reads \"them\".")),
      #("instructions", json.string(instructions)),
    ])
    |> json.to_string
  #(id, "skills", arguments)
}

pub fn a_suggested_skill_is_told_in_full_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  let session = support.fresh("s")
  let turn = support.claimed(ctx, session)
  let long = string.repeat("y", 900) <> "end"
  let calls =
    json.array([suggested("c1", long), suggested("c2", "No.")], fn(call) {
      json.object([
        #("id", json.string(call.0)),
        #("name", json.string(call.1)),
        #("arguments", json.string(call.2)),
      ])
    })
  record(ctx, turn, [
    event("assistant", [#("text", json.string("")), #("tool_calls", calls)]),
    started("c1"),
    result("c1", "Shown to your person. Nothing is saved unless they keep it."),
    started("c2"),
    result("c2", "error: check_failed"),
  ])
  let shown = read(ctx, session)
  assert string.contains(
    shown,
    "\"suggestion\":{\"name\":\"invoices\",\"description\":\"Reads \\\"them\\\".\",\"skill_md\":\"---\\nname: invoices\\ndescription: \\\"Reads \\\\\\\"them\\\\\\\".\\\"\\n---\\n"
      <> long
      <> "\\n\"}",
  )
  assert list.length(string.split(shown, "\"suggestion\":")) == 2
}
