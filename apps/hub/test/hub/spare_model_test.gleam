import agent_loop
import audit
import gleam/dict
import gleam/erlang/process
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{Some}
import gleam/string
import gleam/time/timestamp
import history
import hub/answer
import hub/answer_note
import hub/context
import hub/history_wire
import hub/model_receipt
import hub/model_setting
import hub/model_setting_test
import hub/replay
import hub/replay/run
import hub/replay_examples
import hub/steps
import hub/support
import models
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
  let stored = answer_note.add("{\"text\":\"done\"}", lines)
  let assert Ok(text) = answer.personal(stored)
  assert text == "Answered by local (spare model).\n\ndone"
  assert model_receipt.for_context(text, "local") == "done"
  assert model_receipt.for_context(text, "elsewhere") == text
  assert answer_note.remove(stored, lines) == "{\"text\":\"done\"}"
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
  assert answer.personal(stored)
    == Ok("Answered by local (spare model).\n\ndone")
  assert sessions.session_model(db, session) == Ok(Some(support.model))
  assert replay.saved(db, turn.id) == Ok(run.Finished)
}
