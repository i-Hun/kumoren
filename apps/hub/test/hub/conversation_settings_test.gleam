//// Which settings the engine gets when a change and a turn opening overlap.

import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http
import gleam/json
import gleam/option.{None, Some}
import hub/agent_support
import hub/company_people
import hub/context.{type Context}
import hub/key_support
import hub/model_choice_test
import hub/sql
import hub/support
import hub/written_agent
import pog
import sessions
import storage
import wisp/simulate

fn settings(
  ctx: Context,
  session: String,
  token: String,
  fields: List(#(String, json.Json)),
) -> #(Int, String) {
  simulate.request(http.Put, "/api/v1/sessions/" <> session <> "/settings")
  |> simulate.header("authorization", "Bearer " <> token)
  |> simulate.json_body(json.object(fields))
  |> support.send(ctx, _)
}

fn await_blocked(tx: pog.Connection, attempts: Int) -> Nil {
  let assert Ok(waiting) = sql.waiting_on_us(tx)
  case waiting.rows {
    [] if attempts > 0 -> {
      process.sleep(10)
      await_blocked(tx, attempts - 1)
    }
    _ -> {
      assert waiting.count == 1
    }
  }
}

/// The second transaction starts earlier: the lock must decide which
/// settings apply, not the time when the opening transaction began.
fn race(
  db: pog.Connection,
  first: fn(pog.Connection) -> Nil,
  second: fn(pog.Connection) -> Nil,
) -> Nil {
  use other <- support.with_database
  let ready = process.new_subject()
  let done = process.new_subject()
  process.spawn(fn() {
    let result = {
      use tx <- storage.transaction(other, fn(error) { error })
      let go = process.new_subject()
      process.send(ready, go)
      let assert Ok(Nil) = process.receive(go, within: 3000)
      Ok(second(tx))
    }
    process.send(done, result)
  })
  let assert Ok(go) = process.receive(ready, within: 3000)
  let assert Ok(Nil) = {
    use tx <- storage.transaction(db, fn(error) { error })
    first(tx)
    process.send(go, Nil)
    await_blocked(tx, 200)
    Ok(Nil)
  }
  assert process.receive(done, within: 3000) == Ok(Ok(Nil))
}

type Change {
  Model
  Agent
}

type First {
  Settings
  Opening
}

fn competing(change: Change, first: First) -> Nil {
  use db <- support.with_database
  let config = model_choice_test.settings()
  let ctx = context.build(db, config, None)
  let session = support.fresh("settings")
  let turn = support.fresh("turn")
  let name = support.fresh("agent")
  let field = case change {
    Model -> #("model", json.string("studio"))
    Agent -> {
      agent_support.publish(db, "company", name, 1, "", "New instructions.")
      #("agent", json.string("company/" <> name))
    }
  }
  let assert Ok(sessions.Accepted(sequence)) =
    sessions.accept_message(
      sessions.postgres(db),
      session_id: session,
      request_key: "ask",
      text: session,
      sandbox_name: "local",
    )
  let assert Ok(_) = sessions.bind_model(db, session, support.model)
  let open = fn(tx) {
    let #(_, turns) = sessions.in_transaction(tx)
    assert sessions.open_turn(turns, turn, session, sequence)
      == Ok(sessions.Opened(turn))
  }
  let put = fn(tx) {
    let response =
      settings(context.build(tx, config, None), session, support.access_token, [
        field,
      ])
    case first {
      Settings -> {
        assert response == #(200, "{}")
      }
      Opening -> {
        assert response == #(409, "{\"error\":\"turn_running\"}")
      }
    }
  }
  case first {
    Settings -> race(db, put, open)
    Opening -> race(db, open, put)
  }
  let #(claimed, body) = agent_support.claimed(ctx, session)
  assert claimed.id == turn
  let model = case first, change {
    Settings, Model -> "studio"
    Settings, Agent | Opening, Model | Opening, Agent -> support.model
  }
  assert support.text_of(body, "model") == model
  case first, change {
    Settings, Agent -> {
      let read = decode.at(["agent", "instructions"], decode.string)
      assert json.parse(body, read) == Ok("New instructions.")
    }
    Settings, Model | Opening, Model | Opening, Agent -> {
      let read = decode.at(["agent"], decode.optional(decode.dynamic))
      assert json.parse(body, read) == Ok(None)
    }
  }
  let assert Ok(_) = sessions.fail_turn(ctx.turns, turn, 1, "ended")
  Nil
}

pub fn a_blocked_opening_gets_the_new_model_test() -> Nil {
  competing(Model, Settings)
}

pub fn a_blocked_opening_gets_the_new_agent_test() -> Nil {
  competing(Agent, Settings)
}

pub fn a_model_change_waiting_for_an_opening_is_refused_test() -> Nil {
  competing(Model, Opening)
}

pub fn an_agent_change_waiting_for_an_opening_is_refused_test() -> Nil {
  competing(Agent, Opening)
}

pub fn only_a_started_conversation_accepts_settings_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  let id = support.fresh("settings")
  let put = settings(ctx, id, support.access_token, _)
  let model = #("model", json.string(support.model))
  assert put([model]) == #(404, "{\"error\":\"unknown_session\"}")
  let assert Ok(_) =
    sessions.accept_message(sessions.postgres(db), id, "k", "question", "local")
  let invalid = #(422, "{\"error\":\"invalid_body\"}")
  assert put([]) == invalid
  assert put([#("model", json.null())]) == invalid
  assert put([model, #("agent", json.bool(False))]) == invalid
  assert sessions.session_model(db, id) == Ok(None)
  assert put([model]) == #(200, "{}")
  assert sessions.session_model(db, id) == Ok(Some(support.model))
}

pub fn both_settings_change_or_neither_does_test() -> Nil {
  use db <- support.with_database
  let ctx = context.build(db, model_choice_test.settings(), None)
  let id = support.fresh("settings")
  let name = support.fresh("agent")
  agent_support.publish(db, "company", name, 1, "", "Help.")
  let agent = "company/" <> name
  let assert Ok(_) =
    sessions.accept_message(sessions.postgres(db), id, "k", "question", "local")
  let put = settings(ctx, id, support.access_token, _)
  let base = #("agent", json.null())
  let studio = #("model", json.string("studio"))
  let model = #("model", json.string(support.model))
  assert put([model, #("agent", json.string(agent))]) == #(200, "{}")
  assert put([
      studio,
      #("agent", json.string("company/" <> support.fresh("missing"))),
    ])
    == #(404, "{\"error\":\"unknown_agent\"}")
  assert put([#("model", json.string("retired")), base])
    == #(409, "{\"error\":\"model_unavailable\"}")
  assert sessions.session_model(db, id) == Ok(Some(support.model))
  assert written_agent.of_conversation(ctx, id) == Ok(Some(agent))
  assert put([studio]) == #(200, "{}")
  assert written_agent.of_conversation(ctx, id) == Ok(Some(agent))
  assert put([base]) == #(200, "{}")
  assert written_agent.of_conversation(ctx, id) == Ok(None)
  assert sessions.session_model(db, id) == Ok(Some("studio"))
}

pub fn a_program_cannot_replace_or_clear_its_agent_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  let owner = company_people.someone(db, "Ann")
  let name = support.fresh("agent")
  agent_support.publish(db, "company", name, 1, "", "Help.")
  let agent = "company/" <> name
  let key =
    key_support.key_for(
      ctx,
      owner.id,
      team: None,
      agent: Some(agent),
      seconds: 3600,
    )
  let session = support.fresh("settings")
  let turn = key_support.asked(ctx, key, session)
  let assert Ok(_) = sessions.fail_turn(ctx.turns, turn.id, 1, "ended")
  let put = fn(value) {
    settings(ctx, session, key.secret, [#("agent", value)])
  }
  assert put(json.string(agent)) == #(200, "{}")
  assert put(json.null()) == #(409, "{\"error\":\"other_agent\"}")
  assert put(json.string("company/another"))
    == #(409, "{\"error\":\"other_agent\"}")
  let assert #(200, body) = key_support.read(ctx, key, "sessions/" <> session)
  assert support.text_of(body, "agent") == agent
}

pub fn waiting_and_stopping_turns_still_protect_their_settings_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  let put = fn(id) {
    settings(ctx, id, support.access_token, [#("agent", json.null())])
  }
  let waiting = support.fresh("waiting")
  let first = support.claimed(ctx, waiting)
  let assert Ok(Nil) =
    sessions.wait_claim(db, first.id, 1, Some("2999-01-01T00:00:00Z"))
  let running = #(409, "{\"error\":\"turn_running\"}")
  assert put(waiting) == running
  let assert Ok(sessions.StoppedNow) =
    sessions.stop_turn(ctx.turns, waiting, first.id)
  assert put(waiting) == #(200, "{}")
  let stopping = support.fresh("stopping")
  let second = support.claimed(ctx, stopping)
  let assert Ok(sessions.StopAsked) =
    sessions.stop_turn(ctx.turns, stopping, second.id)
  assert put(stopping) == running
  let assert Ok(_) = sessions.confirm_stop(ctx.turns, second.id, 1)
  assert put(stopping) == #(200, "{}")
}
