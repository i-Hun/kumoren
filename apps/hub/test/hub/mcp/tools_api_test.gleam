//// Find, describe and call the tools of MCP servers, with a stand-in for the
//// gateway that counts what it sends.

import approvals
import audit
import gleam/erlang/process
import gleam/int
import gleam/json
import gleam/list
import gleam/option
import gleam/string
import hub/action_log_support
import hub/context.{Context, McpTools}
import hub/mcp/tools_support.{
  Breaks, Down, Fails, Pretends, Refuses, Says, Works,
}
import hub/send_record
import hub/send_support
import hub/support
import mcp_hub
import sessions

const unknown = "outcome unknown"

fn state(reply: #(Int, String)) -> String {
  let assert #(200, body) = reply
  support.text_of(body, "state")
}

fn ask(
  hub: tools_support.Hub,
  turn: support.Turn,
  tool: String,
  text: String,
) -> #(Int, String) {
  let field = case tool {
    "find_tools" -> "text"
    _ -> "tool"
  }
  tools_support.ask(hub, turn, "q", tool, [
    #(field, json.to_string(json.string(text))),
  ])
}

pub fn a_tool_is_found_described_and_called_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let #(_, turn) = send_support.claimed(hub.context)
  let found =
    send_support.content(ask(hub, turn, "find_tools", "find a customer"))
  let line = hub.server <> "/find: Finds a customer"
  assert string.contains(found, line)
  assert string.contains(
    found,
    hub.server <> "/drop (a person has to allow each call): Deletes a customer",
  )
  // The schemas come one at a time.
  assert !string.contains(found, "object")
  let describe = ask(hub, turn, "describe_tool", _)
  assert send_support.content(describe(hub.server <> "/find"))
    == line <> "\nJSON schema of the arguments: {\"type\":\"object\"}"
  assert string.contains(
    send_support.content(describe("nobody/find")),
    "no such tool",
  )
  assert send_support.content(tools_support.call(
      hub,
      turn,
      "c1",
      "find",
      "{\"id\":7}",
    ))
    == "worked"
  assert tools_support.sends(hub) == 1
}

pub fn a_call_without_a_question_is_sent_once_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let #(_, turn) = send_support.claimed(hub.context)
  let before = action_log_support.mark(hub.db)
  assert send_support.content(tools_support.call(
      hub,
      turn,
      "c1",
      "find",
      "{\"b\":1,\"a\":2}",
    ))
    == "worked"
  assert send_support.content(tools_support.call(
      hub,
      turn,
      "c1",
      "find",
      "{\"a\":2, \"b\":1}",
    ))
    == "worked"
  assert string.contains(
    send_support.content(tools_support.call(hub, turn, "c1", "find", "{}")),
    "other arguments",
  )
  assert string.contains(
    send_support.content(tools_support.call(hub, turn, "c2", "find", "[]")),
    "the arguments must be {",
  )
  assert tools_support.sends(hub) == 1
  let entries = action_log_support.after(hub.db, before)
  let outcomes = fn(name) {
    action_log_support.named(entries, name)
    |> list.map(fn(entry) { entry.action.outcome })
  }
  assert outcomes("mcp.started") == [audit.Allowed]
  assert outcomes("mcp.finished") == [audit.Done]
  // The tool may be gone; what became of the call does not change.
  tools_support.publish(
    hub,
    string.replace(tools_support.text("ask"), "\"find\"", "\"look\""),
  )
  assert send_support.content(tools_support.call(
      hub,
      turn,
      "c1",
      "find",
      "{\"a\":2,\"b\":1}",
    ))
    == "worked"
  assert string.contains(
    send_support.content(tools_support.call(hub, turn, "c3", "find", "{}")),
    "not sent: there is no such tool",
  )
  assert tools_support.sends(hub) == 0
}

pub fn a_lost_answer_is_not_asked_for_again_test() -> Nil {
  use hub <- tools_support.hub(Breaks)
  let #(_, turn) = send_support.claimed(hub.context)
  assert state(tools_support.call(hub, turn, "c1", "find", "{}")) == "unknown"
  assert state(tools_support.call(hub, turn, "c1", "find", "{}")) == "unknown"
  assert tools_support.sends(hub) == 1
}

/// Such as Exa behind a firewall that does not like the address of this host.
pub fn a_server_that_refuses_the_call_is_told_to_the_model_test() -> Nil {
  use hub <- tools_support.hub(Refuses(403))
  let #(_, turn) = send_support.claimed(hub.context)
  let reply = tools_support.call(hub, turn, "c1", "find", "{}")
  assert state(reply) == "done"
  assert string.starts_with(
    send_support.content(reply),
    "not done: the answer was HTTP 403",
  )
  assert tools_support.call(hub, turn, "c1", "find", "{}") == reply
  assert tools_support.sends(hub) == 1
  let #(_, turn) = tools_support.allowed(hub, "c2", "{}")
  let reply = tools_support.call(hub, turn, "c2", "drop", "{}")
  assert state(reply) == "done"
  assert string.contains(send_support.content(reply), "HTTP 403")
}

pub fn a_yes_gives_one_send_through_the_gateway_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let before = action_log_support.mark(hub.db)
  let #(_, turn) = tools_support.allowed(hub, "c1", "{\"id\":7}")
  assert tools_support.sends(hub) == 0
  assert send_support.content(tools_support.call(
      hub,
      turn,
      "c1",
      "drop",
      "{\"id\":7}",
    ))
    == "worked"
  assert send_support.content(tools_support.call(
      hub,
      turn,
      "c1",
      "drop",
      "{\"id\":7}",
    ))
    == "worked"
  assert tools_support.sends(hub) == 1
  let names =
    action_log_support.after(hub.db, before)
    |> action_log_support.targeting(send_record.request_id(turn.id, "c1"))
    |> list.map(fn(entry) { entry.action.name })
  assert list.filter(names, string.starts_with(_, "send."))
    == ["send.started", "send.finished"]
}

pub fn a_person_sees_what_will_be_sent_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let #(session, turn) = send_support.claimed(hub.context)
  assert tools_support.call(hub, turn, "c1", "drop", "{\"z\":1, \"a\":\"x\"}")
    == send_support.waiting
  let assert #(200, _) = send_support.wait(hub.context, turn)
  let assert [card] = send_support.cards(hub.context, session)
  assert card.arguments == "{\"a\":\"x\",\"z\":1}"
  assert string.contains(
    send_support.content({
      let #(_, turn) = send_support.claimed(hub.context)
      tools_support.call(hub, turn, "c1", "drop", "{\"a\":\"\u{202E}x\"}")
    }),
    "invisible",
  )
  assert tools_support.sends(hub) == 0
}

/// The gateway was not reached, or its question comes too late.
pub fn a_call_without_a_question_that_was_not_sent_is_over_test() -> Nil {
  use hub <- tools_support.hub(Down)
  let #(_, turn) = send_support.claimed(hub.context)
  let text = "not sent: the gateway gave no clear answer"
  assert send_support.content(tools_support.call(hub, turn, "c1", "find", "{}"))
    == text
  assert send_support.content(tools_support.call(hub, turn, "c1", "find", "{}"))
    == text
  let params = "{\"_meta\":{\"kumonren.dev/call\":\"c1\"},\"arguments\":{}}"
  let reference = hub.server <> "/find"
  assert tools_support.approve(
      hub,
      turn.token,
      reference,
      params,
      mcp_hub.allow,
    )
    == Ok(mcp_hub.not_approved)
}

pub fn a_server_cannot_pretend_that_the_hub_refused_test() -> Nil {
  use hub <- tools_support.hub(Pretends)
  let #(_, turn) = tools_support.allowed(hub, "c1", "{}")
  assert state(tools_support.call(hub, turn, "c1", "drop", "{}")) == "unknown"
  assert state(tools_support.call(hub, turn, "c2", "find", "{}")) == "unknown"
  assert tools_support.sends(hub) == 2
}

/// What the engine puts into the next request to the model, for a call that asks
/// nobody and for one that a person allowed, and what the hub keeps.
pub fn the_model_gets_no_field_that_the_schema_does_not_name_test() -> Nil {
  let secret = "Ivan SECRET"
  let result = fn(failed: String) -> String {
    "\"result\":{\"isError\":"
    <> failed
    <> ",\"content\":[{\"type\":\"text\",\"text\":\""
    <> secret
    <> "\"}],\"structuredContent\":{\"id\":7,\"name\":\""
    <> secret
    <> "\"}}"
  }
  let error = "\"error\":{\"code\":1,\"message\":\"" <> secret <> "\"}"
  use #(answer, wanted) <- list.each([
    #(result("false"), "{\"id\":7}\n["),
    #(result("true"), "the tool failed: {\"id\":7}\n["),
    #(error, unknown),
  ])
  use hub <- tools_support.hub(Says(answer))
  let schema =
    "{\"type\":\"object\",\"properties\":{\"id\":{\"type\":\"integer\"}}}"
  tools_support.text("ask")
  |> string.replace("{\"type\":\"string\"}", schema)
  |> tools_support.publish(hub, _)
  let #(_, turn) = tools_support.allowed(hub, "c1", "{}")
  use #(id, tool) <- list.each([#("c1", "drop"), #("c2", "find")])
  let first = tools_support.call(hub, turn, id, tool, "{}")
  let content = send_support.content(first)
  assert string.starts_with(content, wanted)
  assert !string.contains(content, "SECRET")
  assert tools_support.call(hub, turn, id, tool, "{}") == first
}

pub fn an_error_of_the_gateway_does_not_quote_the_server_test() -> Nil {
  use hub <- tools_support.hub(Fails("customer SECRET"))
  let #(_, turn) = tools_support.allowed(hub, "c1", "{}")
  use #(id, tool) <- list.each([#("c1", "drop"), #("c2", "find")])
  let reply = tools_support.call(hub, turn, id, tool, "{}")
  assert send_support.content(reply) == "not sent: the gateway failed"
}

pub fn many_calls_at_once_do_not_wait_for_each_other_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let #(_, turn) = send_support.claimed(hub.context)
  let answers = process.new_subject()
  list.repeat(Nil, 30)
  |> list.index_map(fn(_, number) { "c" <> int.to_string(number) })
  |> list.each(fn(id) {
    use <- process.spawn
    process.send(answers, tools_support.call(hub, turn, id, "find", "{}"))
  })
  list.repeat(Nil, 30)
  |> list.each(fn(_) {
    let assert Ok(answer) = process.receive(answers, 20_000)
    assert send_support.content(answer) == "worked"
  })
  assert tools_support.sends(hub) == 30
}

pub fn a_lost_answer_after_a_yes_is_unknown_test() -> Nil {
  use hub <- tools_support.hub(Breaks)
  let #(_, turn) = tools_support.allowed(hub, "c1", "{}")
  let reply = tools_support.call(hub, turn, "c1", "drop", "{}")
  assert state(reply) == "unknown"
  assert string.contains(send_support.content(reply), unknown)
  assert state(tools_support.call(hub, turn, "c1", "drop", "{}")) == "unknown"
  assert tools_support.sends(hub) == 1
}

/// When the gateway asked nobody, nothing was sent, and nothing will be: a late
/// question of the gateway gets a no.
pub fn a_yes_that_the_gateway_did_not_use_is_over_test() -> Nil {
  use hub <- tools_support.hub(Down)
  let #(_, turn) = tools_support.allowed(hub, "c1", "{}")
  assert send_support.content(tools_support.call(hub, turn, "c1", "drop", "{}"))
    == "not sent: the gateway gave no clear answer"
  assert send_support.content(tools_support.call(hub, turn, "c1", "drop", "{}"))
    == "not sent: the gateway gave no clear answer"
  let assert Ok(question) =
    approvals.find_question(hub.db, send_record.request_id(turn.id, "c1"))
  let assert option.Some(question) = question
  assert question.state == approvals.Used
  assert tools_support.sends(hub) == 0
}

/// The gateway may be slow and ask after the hub gave up.
pub fn a_late_question_of_the_gateway_gets_a_no_test() -> Nil {
  use hub <- tools_support.hub(Down)
  let #(_, turn) = tools_support.allowed(hub, "c1", "{}")
  let ask = fn(tool, arguments) {
    let params =
      "{\"_meta\":{\"kumonren.dev/call\":\"c1\"},\"arguments\":"
      <> arguments
      <> "}"
    tools_support.approve(
      hub,
      turn.token,
      hub.server <> "/" <> tool,
      params,
      mcp_hub.allow,
    )
  }
  // Neither for something else than the person allowed, nor for a call that the
  // hub did not make.
  assert ask("drop", "{\"id\":8}") == Ok(mcp_hub.not_approved)
  assert ask("find", "{}") == Ok(mcp_hub.not_approved)
  let _ = tools_support.call(hub, turn, "c1", "drop", "{}")
  assert ask("drop", "{}") == Ok(mcp_hub.not_approved)
}

/// Whoever was asked decides, also when the tool asks nobody any more.
pub fn a_no_counts_when_the_tool_stops_asking_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let #(_, turn) =
    tools_support.decided(hub, "c1", "{}", "deny", fn() {
      tools_support.publish(hub, tools_support.text("allow"))
    })
  assert string.contains(
    send_support.content(tools_support.call(hub, turn, "c1", "drop", "{}")),
    "denied",
  )
  assert tools_support.sends(hub) == 0
  // Another call needs nobody now.
  assert send_support.content(tools_support.call(hub, turn, "c2", "drop", "{}"))
    == "worked"
}

pub fn a_yes_is_used_up_when_the_tool_stops_asking_test() -> Nil {
  use hub <- tools_support.hub_that(Breaks, fn(hub) {
    tools_support.publish(hub, tools_support.text("allow"))
  })
  let #(_, turn) = tools_support.allowed(hub, "c1", "{}")
  assert state(tools_support.call(hub, turn, "c1", "drop", "{}")) == "unknown"
  assert state(tools_support.call(hub, turn, "c1", "drop", "{}")) == "unknown"
  assert tools_support.sends(hub) == 1
}

pub fn a_tool_that_starts_to_ask_is_not_called_without_a_yes_test() -> Nil {
  use hub <- tools_support.hub_that(Works, fn(hub) {
    tools_support.publish(hub, tools_support.text("ask"))
  })
  tools_support.publish(hub, tools_support.text("allow"))
  let #(_, turn) = send_support.claimed(hub.context)
  assert send_support.content(tools_support.call(hub, turn, "c1", "drop", "{}"))
    == "not sent: the hub refused it: needs_yes"
  assert tools_support.sends(hub) == 0
}

pub fn a_turn_stopped_before_the_question_of_the_gateway_sends_nothing_test() -> Nil {
  let waiting = process.new_subject()
  use hub <- tools_support.hub_that(Works, fn(hub) {
    let assert Ok(#(session_id, turn_id)) = process.receive(waiting, 0)
    let assert Ok(_) =
      sessions.stop_turn(hub.context.turns, session_id:, turn_id:)
    Nil
  })
  let #(session_id, turn) = tools_support.allowed(hub, "c1", "{}")
  process.send(waiting, #(session_id, turn.id))
  let assert #(200, _) = tools_support.call(hub, turn, "c1", "drop", "{}")
  assert tools_support.sends(hub) == 0
  let #(session_id, turn) = send_support.claimed(hub.context)
  process.send(waiting, #(session_id, turn.id))
  assert string.contains(
    send_support.content(tools_support.call(hub, turn, "c1", "find", "{}")),
    "not sent",
  )
  assert tools_support.sends(hub) == 0
}

pub fn the_id_of_another_call_gives_no_result_of_it_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let #(_, turn) = tools_support.allowed(hub, "c1", "{}")
  assert send_support.content(tools_support.call(hub, turn, "c1", "drop", "{}"))
    == "worked"
  assert string.contains(
    send_support.content(tools_support.call(
      hub,
      turn,
      "c1",
      "drop",
      "{\"id\":8}",
    )),
    "other arguments",
  )
  assert string.contains(
    send_support.content(tools_support.call(hub, turn, "c1", "find", "{}")),
    "other arguments",
  )
  assert tools_support.sends(hub) == 1
}

pub fn of_twenty_equal_calls_one_is_sent_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let #(_, turn) = tools_support.allowed(hub, "c1", "{}")
  let answers = process.new_subject()
  list.repeat(Nil, 20)
  |> list.each(fn(_) {
    use <- process.spawn
    process.send(answers, tools_support.call(hub, turn, "c1", "drop", "{}"))
  })
  let seen =
    list.repeat(Nil, 20)
    |> list.map(fn(_) {
      let assert Ok(answer) = process.receive(answers, 20_000)
      send_support.content(answer)
    })
  assert tools_support.sends(hub) == 1
  assert list.all(seen, fn(text) {
    text == "worked" || string.contains(text, unknown)
  })
  // Whoever lost the race did not write its no over the answer.
  assert send_support.content(tools_support.call(hub, turn, "c1", "drop", "{}"))
    == "worked"
}

pub fn a_stopped_turn_uses_no_yes_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let #(session_id, turn) = tools_support.allowed(hub, "c1", "{}")
  let assert Ok(_) =
    sessions.stop_turn(hub.context.turns, session_id:, turn_id: turn.id)
  let assert #(409, _) = tools_support.call(hub, turn, "c1", "drop", "{}")
  assert tools_support.sends(hub) == 0
}

pub fn without_a_gateway_there_are_no_tools_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let #(_, turn) = send_support.claimed(hub.context)
  let without =
    tools_support.Hub(..hub, context: Context(..hub.context, mcp: option.None))
  assert ask(without, turn, "find_tools", "customer")
    == #(403, "{\"error\":\"tool_denied\"}")
  let #(_, turn) = send_support.claimed(without.context)
  // The token of the turn does not name them.
  assert ask(hub, turn, "find_tools", "customer")
    == #(403, "{\"error\":\"tool_denied\"}")
}

/// Its server speaks 2025-11-25 and has a key.
fn with_older_server(
  run: fn(tools_support.Hub, process.Subject(List(#(String, String)))) -> Nil,
) -> Nil {
  use hub <- tools_support.hub(Works)
  let assert option.Some(tools) = hub.context.mcp
  string.replace(tools_support.text("ask"), "2026-07-28", "2025-11-25")
  |> tools_support.publish(hub, _)
  let assert Ok(_) =
    mcp_hub.keep_server_key(
      tools.catalog,
      tools.keys,
      scope: "company",
      server: hub.server,
      header: "x-key",
      value: "s3cret",
      person: "local",
    )
  let seen = process.new_subject()
  let gateway = fn(headers, body) {
    process.send(seen, headers)
    tools.gateway(headers, body)
  }
  let mcp = option.Some(McpTools(..tools, gateway:))
  let context = Context(..hub.context, mcp:)
  run(tools_support.Hub(..hub, context:), seen)
}

pub fn a_key_goes_to_the_gateway_and_nowhere_else_test() -> Nil {
  use hub, seen <- with_older_server
  let before = action_log_support.mark(hub.db)
  let #(_, turn) = tools_support.allowed(hub, "c1", "{}")
  use #(id, tool) <- list.each([#("c1", "drop"), #("c2", "find")])
  let assert #(200, reply) = tools_support.call(hub, turn, id, tool, "{}")
  assert !string.contains(reply, "s3cret")
  let assert Ok(headers) = process.receive(seen, 0)
  let assert Ok(key) = list.key_find(headers, "x-kumonren-key")
  assert string.ends_with(key, " s3cret")
  let log = action_log_support.after(hub.db, before) |> string.inspect
  assert !string.contains(log, "s3cret")
}

/// A question about a call that cannot go out would waste the time of a person.
pub fn without_a_key_that_can_be_used_nobody_is_asked_test() -> Nil {
  use hub, seen <- with_older_server
  let #(_, turn) = send_support.claimed(hub.context)
  move(hub)
  use #(id, tool) <- list.each([#("c1", "drop"), #("c2", "find")])
  assert string.contains(
    send_support.content(tools_support.call(hub, turn, id, tool, "{}")),
    "not sent: the key of this server cannot be used",
  )
  assert approvals.find_question(hub.db, send_record.request_id(turn.id, id))
    == Ok(option.None)
  assert process.receive(seen, 0) == Error(Nil)
}

/// Its key is for the last address.
fn move(hub: tools_support.Hub) -> Nil {
  tools_support.text("ask")
  |> string.replace("2026-07-28", "2025-11-25")
  |> string.replace("http://crm/", "http://moved/")
  |> tools_support.publish(hub, _)
}

pub fn a_yes_ends_with_the_key_that_it_was_given_for_test() -> Nil {
  use hub, seen <- with_older_server
  let #(_, turn) =
    tools_support.decided(hub, "c1", "{}", "approve", fn() { move(hub) })
  let call = fn() {
    send_support.content(tools_support.call(hub, turn, "c1", "drop", "{}"))
  }
  let refusal = "not sent: the key of this server cannot be used"
  assert string.contains(call(), refusal)
  // The server comes back to the address of the key, too late for this call.
  string.replace(tools_support.text("ask"), "2026-07-28", "2025-11-25")
  |> tools_support.publish(hub, _)
  assert string.contains(call(), refusal)
  let assert Ok(option.Some(question)) =
    approvals.find_question(hub.db, send_record.request_id(turn.id, "c1"))
  assert question.state == approvals.Used
  assert process.receive(seen, 0) == Error(Nil)
}

pub fn without_the_store_of_keys_nothing_is_sent_test() -> Nil {
  use hub, seen <- with_older_server
  let #(_, turn) = send_support.claimed(hub.context)
  let assert option.Some(tools) = hub.context.mcp
  let keys = tools_support.keys(support.nowhere())
  let mcp = option.Some(McpTools(..tools, keys:))
  let hub = tools_support.Hub(..hub, context: Context(..hub.context, mcp:))
  assert tools_support.call(hub, turn, "c1", "find", "{}")
    == #(503, "{\"error\":\"try_again\"}")
  assert process.receive(seen, 0) == Error(Nil)
}
