import agent_loop
import audit
import gleam/dict
import gleam/erlang/process
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleam/time/timestamp
import history
import hub/answer
import hub/answer_note
import hub/context
import hub/context_plan
import hub/history_wire
import hub/model_choice
import hub/model_receipt
import hub/model_setting
import hub/model_setting_test
import hub/replay
import hub/replay/run
import hub/replay_examples
import hub/steps
import hub/support
import models
import pog
import sessions

const first =
  "{\"content\":\"\",\"reasoning\":\"\",\"tool_calls\":[{\"id\":\"a\",\"name\":\"read\",\"arguments\":\"{}\"}]}"

const last = "{\"content\":\"done\",\"reasoning\":\"\",\"tool_calls\":[]}"

fn metadata(position: Int) -> json.Json {
  let text = case position {
    0 ->
      "{\"kind\":\"opening\",\"profile\":\"personal\",\"reports\":[],\"model\":\"synthetic-model\",\"request_limit\":3,\"context_window\":0,\"max_output_tokens\":0,\"tools\":[{\"name\":\"read\",\"description\":\"Read\",\"parameters\":\"{}\",\"exclusive\":false}]}"
    2 ->
      "{\"kind\":\"completion\",\"number\":1,\"max_output_tokens\":0,\"finish\":\"tool_use\"}"
    3 -> "{\"kind\":\"record\"}"
    4 ->
      "{\"kind\":\"reports\",\"reports\":[{\"call_id\":\"a\",\"outcome\":\"returned\"}]}"
    _ ->
      "{\"kind\":\"completion\",\"number\":2,\"max_output_tokens\":0,\"finish\":\"stop\"}"
  }
  let assert Ok(meta) = json.parse(text, answer.tree_decoder())
  meta
}

fn event(kind: String, id: String, name: String) -> audit.Recorded {
  let facts =
    dict.from_list([
      #("request_id", audit.Code(id)),
      #("route", audit.Code(name)),
    ])
  audit.Recorded(1, audit.Event("t", kind, facts), timestamp.unix_epoch)
}

pub fn a_split_executor_never_looks_up_a_spare_test() -> Nil {
  let assert Ok(config) =
    model_setting_test.fast([#("KUMONREN_MODEL_SPARE", "local")])
  let db = pog.named_connection(process.new_name("no_database"))
  let ctx = context.build(db, config, None)
  assert model_choice.spare(ctx, "child/model-1", "child", "lead") == Ok(None)
}

pub fn split_sends_belong_only_to_their_own_replay_test() -> Nil {
  let lead = event("usage.sent", "t/model-1/spare", "")
  let child = event("usage.sent", "child/model-1", "")
  let events = [
    event("usage.reserved", "t/model-1/spare", "local"),
    lead,
    child,
  ]
  assert model_receipt.sends(events, "t") == [lead]
  assert model_receipt.sends(events, "child") == [child]
  assert model_receipt.note(events, "child") == Ok([])
  assert model_receipt.note(events, "t")
    == Ok(["Answered by local (spare model)."])
}

pub fn a_primary_can_quote_the_disclosure_verbatim_test() -> Nil {
  let original = "Answered by local (spare model).\n\ndone"
  let checked =
    json.object([#("text", json.string(original))]) |> json.to_string
  let stored = answer_note.store(checked, [], [])
  assert context_plan.checked([#(1, ["quote"], stored)])
    == [#(1, ["quote"], original)]
  assert answer_note.present(stored) == checked
}

pub fn a_changed_spare_cannot_enter_historical_context_test() -> Nil {
  let original = "{\"text\":\"done\"}"
  let lines = ["Answered by local (spare model)."]
  let stored = answer_note.store(original, lines, ["The plan ended."])
  let assert Ok(off) = model_setting_test.fast([])
  let db = pog.named_connection(process.new_name("no_database"))
  let later = context.build(db, off, None)
  assert answer_note.disclosure(later, "next", support.model) == Ok([])
  assert context_plan.checked([#(1, ["q"], stored)]) == [#(1, ["q"], "done")]
  assert answer.personal(answer_note.present(stored))
    == Ok("Answered by local (spare model).\nThe plan ended.\n\ndone")
  assert answer_note.as_the_engine_ended(sessions.Done(stored, ""), [
      "The plan ended.",
    ])
    == sessions.Done(original, "")
}

pub fn a_comparison_keeps_its_own_note_in_context_test() -> Nil {
  let original = "{\"deltas\":[],\"note\":\"checked\"}"
  let lines = ["Answered by local (spare model)."]
  let stored = answer_note.store(original, lines, [])
  assert context_plan.checked([#(1, ["q"], stored)]) == [#(1, ["q"], original)]
  assert answer_note.present(stored)
    == "{\"deltas\":[],\"note\":\"Answered by local (spare model).\"}"
  assert answer_note.as_the_engine_ended(sessions.Done(stored, "draft"), [])
    == sessions.Done(original, "draft")
}

pub fn the_saved_spare_must_match_its_own_reservation_test() -> Nil {
  let id = "t/model-2"
  let events = [
    event("usage.reserved", id, "primary"),
    event("usage.reserved", id <> "/spare", "local"),
    event("usage.sent", id <> "/spare", ""),
    event("usage.sent", "t/summary-3", ""),
    event("usage.sent", "child/model-1", ""),
  ]
  assert model_receipt.primary(events, id, "local", "local") == Ok("primary")
  let wrong = Error(model_receipt.OtherModel)
  assert model_receipt.primary(events, id, "local", "primary") == wrong
  assert model_receipt.primary(events, id, "primary", "local") == wrong
  assert model_receipt.primary(events, "t/model-1", "local", "local") == wrong
  let assert Ok(lines) = model_receipt.note(events, "t")
  let stored = answer_note.store("{\"text\":\"done\"}", lines, [])
  let assert Ok(text) = answer.personal(answer_note.present(stored))
  assert text == "Answered by local (spare model).\n\ndone"
  assert answer_note.original(stored) == "{\"text\":\"done\"}"
  let later = list.append(events, [event("usage.sent", "t/model-3", "")])
  assert model_receipt.note(later, "t") == Ok([])
}

pub fn one_tool_then_the_spare_answers_and_the_same_turn_replays_test() -> Nil {
  use db <- support.with_database
  let assert Ok(config) =
    model_setting_test.fast([#("KUMONREN_MODEL_SPARE", "local")])
  let assert [other] = config.additional_models
  let calls = process.new_subject()
  let sends = process.new_subject()
  let primary =
    models.provider(fn(request) {
      process.send(sends, #(request.request_id, request.input))
      case string.ends_with(request.request_id, "/model-1") {
        True -> Ok(models.Answer(support.model, first, 100, 10, 0, 0))
        False -> {
          assert string.contains(request.input, "already done")
          Error(models.Interrupted(models.Refused(429, models.NotAsked)))
        }
      }
    })
  let spare =
    models.provider(fn(request) {
      process.send(sends, #(request.request_id, request.input))
      assert request.route == "local"
      Ok(models.Answer("local", last, 100, 10, 0, 0))
    })
  let session = support.fresh("spare")
  let turn = support.claimed(support.hub(db, Some(primary)), session)
  let assert Ok(retry) = models.retry_policy(3, 1, 1000, 620_000)
  let ctx =
    context.Context(
      ..context.build(db, config, Some(primary)),
      additional_models: [model_setting.Model(..other, provider: spare)],
      retry:,
    )
  let send = fn(action, key, body) {
    support.call(ctx, turn, turn.token, action, key, body)
  }
  assert send("model-calls", "direct", support.model_body("local"))
    == #(403, "{\"error\":\"model_not_allowed\"}")
  let record = fn(position, entries, _) {
    let events =
      list.map(entries, fn(entry) {
        history.Recorded(0, replay_examples.event(entry))
      })
    let assert #(200, _) =
      send("events", "journal-" <> int.to_string(position), [
        #("events", history_wire.journal(events)),
        #("replay", metadata(position)),
      ])
    Ok(Nil)
  }
  let opening = [
    agent_loop.said(agent_loop.system_message("rules")),
    agent_loop.said(agent_loop.user_message("task")),
  ]
  let Ok(Nil) = record(0, opening, [])
  let ports =
    agent_loop.turn_ports(
      complete: fn(request) {
        let input =
          "{\"messages\":"
          <> agent_loop.messages_json(request.messages)
          <> ",\"tools\":"
          <> agent_loop.tools_json(request.tools)
          <> "}"
        let key = "model-" <> int.to_string(request.number)
        let body = support.model_body_with(support.model, input)
        let assert #(200, result) = send("model-calls", key, body)
        case request.number {
          1 -> {
            assert support.text_of(result, "output") == first
            Ok(agent_loop.completion(
              "",
              "",
              [agent_loop.tool_call("a", "read", "{}")],
              agent_loop.tool_use,
            ))
          }
          _ -> {
            assert send("model-calls", key, body) == #(200, result)
            let assert #(409, _) =
              send("model-calls", key, support.model_body(support.model))
            assert string.contains(result, "\"charged_micro\":340")
            let output = support.text_of(result, "output")
            Ok(agent_loop.completion(
              support.text_of(output, "content"),
              "",
              [],
              agent_loop.stopped,
            ))
          }
        }
      },
      execute: fn(batch) {
        let assert [call] = batch
        process.send(calls, call.id)
        [agent_loop.returned(call.id, "already done")]
      },
      record:,
      control: agent_loop.continue_turn,
      steering: fn() { Ok([]) },
      steer_policy: agent_loop.skip_batches,
    )
  let tools = [agent_loop.shared_tool("read", "Read", json.object([]))]
  let result =
    agent_loop.run_turn(ports, agent_loop.turn_config(tools, 3, 0, 0), opening)
  assert result.end == agent_loop.TurnFinished("done")
  assert support.count(calls) == 1
  let assert Ok(_) = process.receive(sends, 0)
  let id = turn.id <> "/model-2"
  let assert Ok(#(base, input)) = process.receive(sends, 0)
  assert base == id
  list.each(["/2", "/3", "/spare"], fn(suffix) {
    assert process.receive(sends, 0) == Ok(#(id <> suffix, input))
  })
  assert process.receive(sends, 0) == Error(Nil)
  let assert Ok(events) = audit.events(db, turn.id)
  let charged =
    list.filter(events, fn(row) { row.event.kind == "usage.settled" })
  let assert [_, charge] = charged
  assert steps.code(charge.event, "model_actual") == Some("local")
  assert steps.code(charge.event, "request_id") == Some(id <> "/spare")
  let assert #(200, _) =
    send("finish", "finish", [
      #("answer", json.string("{\"text\":\"done\"}")),
      #("private_draft", json.string("")),
    ])
  let assert [sessions.Done(stored, _)] = support.states(ctx, session)
  assert answer_note.original(stored) == "{\"text\":\"done\"}"
  let disabled = context.Context(..ctx, additional_models: [])
  let changed = model_setting.Model(..other, model: "elsewhere")
  list.each(
    [ctx, disabled, context.Context(..ctx, additional_models: [changed])],
    fn(later) {
      let assert #(200, body) = support.read(later, session)
      assert string.contains(body, "Answered by local (spare model).")
      assert !string.contains(body, "Answered by elsewhere")
    },
  )
  assert sessions.session_model(db, session) == Ok(Some(support.model))
  assert replay.saved(db, turn.id) == Ok(run.Finished)
}
