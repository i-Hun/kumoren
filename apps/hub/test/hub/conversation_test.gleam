//// The public working copy is the message list of the engine's model request.

import agent_loop
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/json
import gleam/option.{None, Some}
import gleam/string
import history
import hub/context.{type Context, Context}
import hub/context_plan
import hub/handoff
import hub/history_wire
import hub/split_guard
import hub/support.{type Turn}
import identity
import models
import sessions
import usage

fn personal() -> Context {
  let ctx = support.hub(support.database(), None)
  support.drain(ctx)
  support.in_sandbox(ctx, support.fresh("sandbox"))
}

fn ask(ctx: Context, session: String, question: String) -> Turn {
  let request =
    support.post(
      "/api/v1/sessions/" <> session <> "/messages",
      support.access_token,
      support.fresh("key"),
      [#("text", json.string(question))],
    )
  let assert #(202, _) = support.send(ctx, request)
  let #(claim_key, body) = support.claim_until(ctx, question, 1000)
  let turn =
    support.Turn(
      id: support.text_of(body, "turn_id"),
      token: support.text_of(body, "token"),
      claim_key:,
    )
  let opening =
    history_wire.messages([history.System("rules"), history.User(question)])
  let assert #(200, _) =
    support.call(ctx, turn, turn.token, "events", "opening", [
      #("events", opening),
    ])
  turn
}

fn correct(ctx: Context, session: String, turn: Turn, text: String) -> Nil {
  assert ctx.accept_message(session, "edit", text, "local")
    == Ok(sessions.Accepted(2))
  let event =
    json.object([
      #("kind", json.string("user")),
      #("sequence", json.int(2)),
      #("text", json.string(text)),
    ])
  let assert #(200, _) =
    support.call(ctx, turn, turn.token, "events", "edit", [
      #("events", json.preprocessed_array([event])),
    ])
  Nil
}

fn finish(ctx: Context, turn: Turn, text: String) -> Nil {
  let answer = json.object([#("text", json.string(text))]) |> json.to_string
  let assert #(200, _) =
    support.call(ctx, turn, turn.token, "finish", "end", [
      #("answer", json.string(answer)),
      #("private_draft", json.string("not for the model")),
    ])
  Nil
}

fn prepare(ctx: Context, turn: Turn) -> String {
  let assert #(200, body) =
    support.call(ctx, turn, turn.token, "context", "context", [
      #("tools_bytes", json.int(100)),
    ])
  body
}

fn messages(body: String, field: String) -> List(history.Event) {
  let decoder = decode.list(history_wire.event_decoder())
  let assert Ok(messages) = json.parse(body, decode.at([field], decoder))
  messages
}

pub fn second_model_request_sees_the_first_question_and_answer_test() -> Nil {
  let ctx = personal()
  let session = support.fresh("dialog")
  let question = "Remember the colour of " <> session
  let follow_up = "Which colour was " <> session <> "?"
  let first = ask(ctx, session, question)
  correct(ctx, session, first, "Remember blue")
  finish(ctx, first, "Blue")
  let second = ask(ctx, session, follow_up)
  let assert #(200, journal) =
    support.call(ctx, second, second.token, "history", "read", [])
  assert messages(journal, "entries")
    == [
      history.Said(history.System("rules")),
      history.Said(history.User(follow_up)),
    ]
  assert messages(prepare(ctx, second), "messages")
    == [
      history.Said(history.System("rules")),
      history.Said(history.User(question)),
      history.Said(history.User("Remember blue")),
      history.Said(history.ModelReply("Blue", "", [])),
      history.Said(history.User(follow_up)),
    ]
}

pub fn tools_are_measured_only_after_the_first_reply_of_this_turn_test() -> Nil {
  let provider =
    models.provider(fn(_) {
      Ok(models.Answer(
        support.model,
        "{\"content\":\"Blue\",\"tool_calls\":[]}",
        100,
        10,
        0,
        0,
      ))
    })
  let base = personal()
  let assert Ok(route) = models.caching(base.route, 100_000, 1_250_000, True)
  let ctx =
    Context(..base, route:, provider: Some(provider), input_tokens: 8192)
  let session = support.fresh("tools")
  let tools =
    agent_loop.tools_json([
      agent_loop.shared_tool(
        "atlas.read",
        string.repeat("x", 2400),
        json.object([]),
      ),
    ])
  let bytes = string.code_unit_size(tools)
  let send = fn(turn: Turn, messages) {
    let input =
      "{\"messages\":"
      <> agent_loop.messages_json(messages)
      <> ",\"tools\":"
      <> tools
      <> "}"
    let assert #(200, _) =
      support.call(
        ctx,
        turn,
        turn.token,
        "model-calls",
        "model-1",
        support.model_body_with(support.model, input),
      )
    let reply = history_wire.messages([history.ModelReply("Blue", "", [])])
    let assert #(200, _) =
      support.call(ctx, turn, turn.token, "events", "reply", [
        #("events", reply),
      ])
    Nil
  }
  let first = ask(ctx, session, "Colour?")
  let rules = agent_loop.system_message("rules")
  let question = agent_loop.user_message("Colour?")
  send(first, [rules, question])
  finish(ctx, first, "Blue")

  let text = string.repeat("why ", 250)
  let turn = ask(ctx, session, text)
  let small = Context(..ctx, input_tokens: bytes + 600)
  let assert Ok(#(history.TooLarge(_, 600), 600)) =
    context_plan.plan_with_limit(small, turn.id, bytes)
  send(turn, [
    rules,
    question,
    agent_loop.assistant_message("Blue", "", []),
    agent_loop.user_message(text),
  ])
  let restart =
    Context(
      ..ctx,
      answers: models.postgres(ctx.db),
      history: history.postgres(ctx.db),
    )
  let assert Ok(#(history.Ready(..), now)) =
    context_plan.plan_with_limit(restart, turn.id, bytes)
  assert now > restart.input_tokens - bytes
  let assert Ok(grant) =
    identity.verify_turn_token(ctx.turn_key, ctx.clock, turn.token, turn.id)
  let assert Ok(allowance) = split_guard.allowance(ctx, session, turn.id)
  let assert Ok(events) = history.read_history(restart.history, turn.id)
  let build = fn(context) {
    handoff.build(
      context,
      grant,
      allowance,
      events,
      [history.ModelReply("Blue", "", [])],
      tools,
      100,
    )
  }
  let assert Ok(Some(_)) = build(restart)
  // Reconstructing the first request must not apply either turn's discount.
  assert build(small) == Ok(None)
}

const summary_key = "summary--1-100"

fn summarize(
  ctx: Context,
  turn: Turn,
  through: Int,
  text: String,
) -> #(Int, String) {
  let event =
    json.object([
      #("kind", json.string("summary")),
      #("through", json.int(through)),
      #("text", json.string(text)),
    ])
  support.call(ctx, turn, turn.token, "events", summary_key, [
    #("events", json.preprocessed_array([event])),
  ])
}

fn pay(ctx: Context, turn: Turn) -> #(Int, String) {
  support.call(ctx, turn, turn.token, "model-calls", summary_key, [
    #("model", json.string(support.model)),
    #("tools_bytes", json.int(100)),
  ])
}

fn work(ctx: Context, turn: Turn, key: String) -> #(Int, String) {
  let events =
    history_wire.messages([
      history.ModelReply("", "private reasoning", [
        history.ToolCall("a", "read", "{}"),
      ]),
      history.ToolResult("a", "private result", None),
    ])
  support.call(ctx, turn, turn.token, "events", key, [#("events", events)])
}

fn edit(ctx: Context, turn: Turn, key: String) -> #(Int, String) {
  support.call(ctx, turn, turn.token, "edit-result", key, [
    #("result", json.int(4)),
    #("action", json.string("remove")),
  ])
}

const reused = #(409, "{\"error\":\"idempotency_key_reused\"}")

pub fn a_journal_batch_or_edit_owns_its_key_before_a_summary_test() -> Nil {
  let sends = process.new_subject()
  let provider = support.provider(sends, support.model, fn() { Nil })
  let ctx = Context(..personal(), provider: Some(provider), input_tokens: 3000)
  let check = fn(is_edit) {
    let session = support.fresh("keys")
    finish(ctx, ask(ctx, session, session), string.repeat("blue ", 460))
    let turn = ask(ctx, session, string.repeat("why ", 180) <> session)
    case is_edit {
      True -> {
        assert work(ctx, turn, "work").0 == 200
        assert edit(ctx, turn, summary_key).0 == 200
      }
      False -> {
        assert work(ctx, turn, summary_key).0 == 200
      }
    }
    assert support.text_of(prepare(ctx, turn), "state") == "summarize"
    assert summarize(ctx, turn, -1, "private result") == reused
    assert pay(ctx, turn) == reused
    assert support.count(sends) == 0
    finish(ctx, turn, "checked")
  }
  check(False)
  check(True)
}

pub fn an_engine_cannot_publish_a_summary_of_its_choice_test() -> Nil {
  let sends = process.new_subject()
  let provider = support.provider(sends, support.model, fn() { Nil })
  let ctx = Context(..personal(), provider: Some(provider))
  let id = support.fresh("unsolicited")
  finish(ctx, ask(ctx, id, id), "public")
  let turn = ask(ctx, id, "follow " <> id)
  assert work(ctx, turn, "work").0 == 200
  assert summarize(ctx, turn, -1, "private result").0 == 409
  assert pay(ctx, turn).0 == 409
  assert support.count(sends) == 0
  finish(ctx, turn, "checked")
  let next = ask(ctx, id, "again " <> id)
  let ready = prepare(ctx, next)
  assert string.contains(ready, "public")
  assert !string.contains(ready, "private result")
}

pub fn a_paid_session_summary_survives_the_next_turn_test() -> Nil {
  let sends = process.new_subject()
  let provider =
    models.provider(fn(request) {
      process.send(sends, request.input)
      Ok(models.Answer(
        model: support.model,
        output: "{\"content\":\"Blue\",\"reasoning\":\"private\",\"tool_calls\":[]}",
        input_tokens: 100,
        output_tokens: 10,
        cached_input_tokens: 0,
        cache_write_tokens: 0,
      ))
    })
  let ctx = Context(..personal(), input_tokens: 3000, provider: Some(provider))
  let session = support.fresh("summary")
  let first = ask(ctx, session, "Read " <> session)
  correct(ctx, session, first, "Only the colour")
  let answer = string.repeat("blue ", 460)
  finish(ctx, first, answer)
  let question = string.repeat("why ", 180) <> session
  let second = ask(ctx, session, question)
  assert work(ctx, second, "work").0 == 200
  let plan = prepare(ctx, second)
  assert support.text_of(plan, "state") == "summarize"
  assert messages(plan, "source")
    == [
      history.Said(history.User("Read " <> session)),
      history.Said(history.User("Only the colour")),
      history.Said(history.ModelReply(answer, "", [])),
    ]
  let assert Ok(through) = json.parse(plan, decode.at(["through"], decode.int))
  assert through == -1
  assert summarize(ctx, second, -2, "skip the task").0 == 409
  assert summarize(ctx, second, through, "private result").0 == 409
  let forged = [
    #("tools_bytes", json.int(100)),
    ..support.model_body_with(support.model, "{\"messages\":[]}")
  ]
  assert support.call(
      ctx,
      second,
      second.token,
      "model-calls",
      summary_key,
      forged,
    ).0
    == 422
  let assert #(200, paid) = pay(ctx, second)
  assert support.text_of(paid, "summary") == "Blue"
  let assert Ok(input) = process.receive(sends, within: 0)
  let message = {
    use role <- decode.field("role", decode.string)
    use content <- decode.field("content", decode.string)
    decode.success(#(role, content))
  }
  let assert Ok([
    #("user", opening),
    #("user", "Only the colour"),
    #("assistant", checked),
    #("user", instruction),
  ]) = json.parse(input, decode.at(["messages"], decode.list(message)))
  assert opening == "Read " <> session
  assert checked == answer
  assert string.contains(instruction, "Retell")
  assert !string.contains(input, "private")
  assert !string.contains(input, question)
  // The paid route saved the summary, even if the engine lost the reply.
  assert support.text_of(prepare(ctx, second), "state") == "ready"
  assert summarize(ctx, second, through, "Blue").0 == 200
  assert summarize(ctx, second, through, "changed") == reused
  assert summarize(ctx, second, -2, "Blue") == reused
  assert work(ctx, second, summary_key) == reused
  assert edit(ctx, second, summary_key) == reused
  assert edit(ctx, second, "progress").0 == 200
  assert pay(ctx, second) == #(200, paid)
  assert summarize(ctx, second, through, "Blue").0 == 200
  finish(ctx, second, "Because")
  let third = ask(ctx, session, "Again " <> session)
  let ready = prepare(ctx, third)
  assert support.text_of(ready, "state") == "ready"
  assert support.count(sends) == 0
  assert ctx.turn_costs([second.id, third.id])
    == Ok([#(second.id, usage.TurnCost(120, 0))])
  assert messages(ready, "messages")
    == [
      history.Said(history.System("rules")),
      history.Said(history.User("Read " <> session)),
      history.Said(history.User("Only the colour")),
      history.Said(history.User("Summary of the earlier work:\nBlue")),
      history.Said(history.User(question)),
      history.Said(history.ModelReply("Because", "", [])),
      history.Said(history.User("Again " <> session)),
    ]
}

pub fn a_paid_retry_after_a_later_cut_does_not_rewind_or_charge_test() -> Nil {
  let sends = process.new_subject()
  let provider =
    models.provider(fn(request) {
      process.send(sends, request.request_id)
      let text = case string.ends_with(request.request_id, summary_key) {
        True -> "first"
        False -> "both"
      }
      Ok(models.Answer(
        model: support.model,
        output: "{\"content\":\"" <> text <> "\",\"tool_calls\":[]}",
        input_tokens: 100,
        output_tokens: 10,
        cached_input_tokens: 0,
        cache_write_tokens: 0,
      ))
    })
  let ctx = Context(..personal(), input_tokens: 3000, provider: Some(provider))
  let id = support.fresh("rounds")
  let long = string.repeat("blue ", 440)
  finish(ctx, ask(ctx, id, "one " <> id), long)
  finish(ctx, ask(ctx, id, "two " <> id), long)
  let turn = ask(ctx, id, string.repeat("why ", 180) <> id)
  let assert #(200, first) = pay(ctx, turn)
  assert support.text_of(first, "summary") == "first"
  let assert #(200, second) =
    support.call(ctx, turn, turn.token, "model-calls", "summary--2-100", [
      #("model", json.string(support.model)),
      #("tools_bytes", json.int(100)),
    ])
  assert support.text_of(second, "summary") == "both"
  assert pay(ctx, turn) == #(200, first)
  assert summarize(ctx, turn, -1, "first").0 == 200
  assert summarize(ctx, turn, -1, "both") == reused
  assert string.contains(prepare(ctx, turn), "earlier work:\\nboth")
  assert support.count(sends) == 2
}

pub fn only_checked_answers_cross_turns_test() -> Nil {
  let ctx = personal()
  let session = support.fresh("private")
  let partial = fn(question) {
    let turn = ask(ctx, session, question <> session)
    let work =
      history_wire.messages([
        history.ModelReply("partial", "thinking", [
          history.ToolCall("a", "read", "{}"),
        ]),
        history.ToolResult("a", "private result", None),
      ])
    let assert #(200, _) =
      support.call(ctx, turn, turn.token, "events", "work", [
        #("events", work),
      ])
    turn
  }
  let failed = partial("fail")
  let assert #(200, _) =
    support.call(ctx, failed, failed.token, "fail", "end", [
      #("code", json.string("failed")),
    ])
  let stopped = partial("stop")
  let assert Ok(sessions.StopAsked) =
    sessions.stop_turn(ctx.turns, session, stopped.id)
  let assert Ok(sessions.StopConfirmed) =
    sessions.confirm_stop(ctx.turns, stopped.id, 1)
  finish(ctx, partial("done"), "Public")
  let last = ask(ctx, session, "continue" <> session)
  assert messages(prepare(ctx, last), "messages")
    == [
      history.Said(history.System("rules")),
      history.Said(history.User("done" <> session)),
      history.Said(history.ModelReply("Public", "", [])),
      history.Said(history.User("continue" <> session)),
    ]
}
