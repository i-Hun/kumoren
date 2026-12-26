//// A person stops a turn over HTTP: from then on the engine gets nothing and
//// pays for nothing, and the turn has no answer.

import audit
import gleam/dict
import gleam/erlang/process
import gleam/http
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import history
import hub/context.{type Context, Context}
import hub/support.{type Turn}
import hub/wake_loop
import models
import sessions
import trigger_wakes
import wisp/simulate

const stopping = #(200, "{\"state\":\"stopping\"}")

const stopped = #(200, "{\"state\":\"stopped\"}")

const refused = #(409, "{\"error\":\"turn_stopped\"}")

fn stop_with(
  context: Context,
  session: String,
  turn_id: String,
  token: String,
) -> #(Int, String) {
  let path = "/api/v1/sessions/" <> session <> "/turns/" <> turn_id <> "/stop"
  simulate.request(http.Post, path)
  |> simulate.header("authorization", "Bearer " <> token)
  |> support.send(context, _)
}

fn stop(context: Context, session: String, turn_id: String) -> #(Int, String) {
  stop_with(context, session, turn_id, support.access_token)
}

fn confirm(context: Context, turn: Turn) -> #(Int, String) {
  support.call(context, turn, turn.token, "stopped", "stopped", [])
}

fn turn_id(context: Context, session: String) -> String {
  let assert Ok([sessions.Entry(turn: Some(turn), ..)]) =
    sessions.read_session(context.turns, session_id: session)
  turn.turn_id
}

pub fn a_waiting_turn_stops_at_once_test() -> Nil {
  use database <- support.with_database
  let context = support.hub(database, None)
  let session = support.fresh("s")
  let assert #(202, _) = support.message(context, session, "Compare")
  let id = turn_id(context, session)
  let wake = support.fresh("wake")
  let assert Ok(Nil) =
    trigger_wakes.add(database, wake, "local", session, "local", 1, "")
  assert stop(context, session, id) == stopped
  assert trigger_wakes.fire(database, wake, "late") == Ok(None)
  assert stop(context, session, id) == stopped
  assert support.states(context, session) == [sessions.Stopped]
}

pub fn stop_cancels_both_watching_and_pending_delivery_test() -> Nil {
  use db <- support.with_database
  let context = support.with_sandboxes(support.hub(db, None))
  support.drain(context)
  let session = support.fresh("s")
  let turn = support.claimed(context, session)
  let add = fn() {
    let id = support.fresh("wake")
    let assert Ok(Nil) =
      trigger_wakes.add(db, id, "local", session, "local", 1, "")
    id
  }
  let waiting = add()
  let fired = add()
  let assert Ok(Some(_)) = trigger_wakes.fire(db, fired, "ready")
  assert stop(context, session, support.fresh("turn"))
    == #(404, "{\"error\":\"unknown_turn\"}")
  let assert Ok(open) = trigger_wakes.open(db)
  let assert Ok(loaded) = list.find(open, fn(wake) { wake.id == fired })
  assert list.any(open, fn(wake) { wake.id == waiting })

  assert stop(context, session, turn.id) == stopping
  let assert #(200, _) = confirm(context, turn)
  let stopped_box = fn(_, _, _) { Error(wake_loop.Stopped) }
  wake_loop.pass(context, stopped_box)
  assert support.states(context, session) == [sessions.Stopped]
  // A pass already in progress may still hold the message it read before Stop.
  wake_loop.check(context, stopped_box, loaded)
  assert support.states(context, session) == [sessions.Stopped]
}

pub fn only_the_owner_of_the_session_stops_its_turn_test() -> Nil {
  use database <- support.with_database
  let context = support.hub(database, None)
  let session = support.fresh("s")
  let turn = support.claimed(context, session)
  let unauthorized = #(401, "{\"error\":\"unauthorized\"}")
  assert stop_with(context, session, turn.id, support.engine_token)
    == unauthorized
  assert stop_with(context, session, turn.id, turn.token) == unauthorized
  let unknown = #(404, "{\"error\":\"unknown_turn\"}")
  assert stop(context, support.fresh("s"), turn.id) == unknown
  assert stop(context, session, support.fresh("turn")) == unknown
  assert stop(context, session, "a.b")
    == #(422, "{\"error\":\"invalid_turn_id\"}")
  assert support.states(context, session) == [sessions.Running]
}

pub fn after_stop_the_engine_gets_nothing_test() -> Nil {
  use db <- support.with_database
  let sends = process.new_subject()
  let provider = support.provider(sends, support.model, fn() { Nil })
  let context = support.hub(db, Some(provider)) |> support.comparing
  let #(name, source) = support.document(context)
  let session = support.fresh("s")
  let turn = support.claimed(context, session)
  let tool = support.tool_body("atlas.read", name)
  let assert #(200, _) =
    support.call(context, turn, turn.token, "tool-calls", "t", tool)
  // An engine cannot end a turn as stopped on its own.
  assert confirm(context, turn) == #(409, "{\"error\":\"stop_not_requested\"}")

  assert stop(context, session, turn.id) == stopping
  assert stop(context, session, turn.id) == stopping
  let #(_, body) = support.read(context, session)
  assert string.contains(body, "\"state\":\"stopping\"")
  let everything_is_refused = fn() {
    use #(action, body) <- list.each([
      #("model-calls", support.model_body(support.model)),
      #("tool-calls", tool),
      #("renew", []),
      #("finish", support.finish_body(name, support.first_sessions(source))),
      #("fail", [#("code", json.string("engine_stopped"))]),
    ])
    assert support.call(context, turn, turn.token, action, "k", body) == refused
  }
  everything_is_refused()

  assert confirm(context, turn)
    == #(200, "{\"state\":\"stopped\",\"replayed\":false}")
  assert confirm(context, turn)
    == #(200, "{\"state\":\"stopped\",\"replayed\":true}")
  assert stop(context, session, turn.id) == stopped
  everything_is_refused()
  assert support.count(sends) == 0
  let #(_, body) = support.read(context, session)
  assert string.contains(body, "\"state\":\"stopped\"")
  assert !string.contains(body, "\"answer\"")
  assert string.contains(body, "\"settled_micro\":0,\"held_micro\":0")
  let assert Ok(events) = audit.events(db, turn.id)
  assert list.map(events, fn(event) { event.event.kind })
    == [
      "turn.opened", "turn.claimed", "tool.read", "turn.stop_requested",
      "turn.stopped",
    ]
}

pub fn an_answered_turn_does_not_stop_test() -> Nil {
  use database <- support.with_database
  let context = support.hub(database, None) |> support.comparing
  let #(name, source) = support.document(context)
  let session = support.fresh("s")
  let turn = support.claimed(context, session)
  let assert #(200, _) =
    support.call(
      context,
      turn,
      turn.token,
      "tool-calls",
      "t",
      support.tool_body("atlas.read", name),
    )
  let body = support.finish_body(name, support.first_sessions(source))
  let assert #(200, _) =
    support.call(context, turn, turn.token, "finish", "f", body)
  assert stop(context, session, turn.id)
    == #(409, "{\"error\":\"turn_finished\"}")
  let assert [sessions.Done(..)] = support.states(context, session)
  Nil
}

/// The steps of the turn stay as they were, whoever writes the next one: the
/// engine, or the one that took the turn over before the stop.
pub fn after_stop_the_history_takes_and_gives_nothing_test() -> Nil {
  use taken_over <- list.each([False, True])
  use db <- support.with_database
  let context = support.hub(db, None)
  let session = support.fresh("s")
  support.drain(context)
  let first = case taken_over {
    True -> Context(..context, claim_seconds: 1)
    False -> context
  }
  let turn = support.claimed(first, session)
  let events = fn(text) {
    let event = [#("kind", json.string("user")), #("text", json.string(text))]
    [#("events", json.array([event], json.object))]
  }
  let assert #(200, _) =
    support.call(first, turn, turn.token, "events", "before", events("task"))
  let turn = case taken_over {
    False -> turn
    True -> {
      process.sleep(1100)
      let #(claim_key, body) =
        support.claim_until(context, "Compare " <> session, 1000)
      support.Turn(..turn, token: support.text_of(body, "token"), claim_key:)
    }
  }
  let kept = history.read_history(context.history, turn_id: turn.id)
  let assert Ok([_]) = kept
  assert stop(context, session, turn.id) == stopping

  let everything_is_refused = fn() {
    use #(action, body) <- list.each([
      #("events", events("late")),
      #("history", []),
      #("context", [#("tools_bytes", json.int(0))]),
      #("list-results", []),
      #("read-result", [#("result", json.int(1)), #("offset", json.int(0))]),
      #("edit-result", [
        #("result", json.int(1)),
        #("action", json.string("remove")),
      ]),
    ])
    assert support.call(context, turn, turn.token, action, "late", body)
      == refused
  }
  everything_is_refused()
  // The lost reply of a stored record is no way around the stop.
  assert support.call(
      context,
      turn,
      turn.token,
      "events",
      "before",
      events("task"),
    )
    == refused
  let assert #(200, _) = confirm(context, turn)
  everything_is_refused()
  assert history.read_history(context.history, turn_id: turn.id) == kept
}

/// The hub has already sent the request, so it is paid at its true price, also
/// when the interrupted engine ends the turn before the provider answers.
pub fn a_model_call_that_was_sent_is_settled_after_stop_test() -> Nil {
  use confirmed_during <- list.each([False, True])
  use db <- support.with_database
  let sends = process.new_subject()
  let context = support.hub(db, None) |> support.comparing
  let #(name, source) = support.document(context)
  let session = support.fresh("s")
  let turn = support.claimed(context, session)
  let assert #(200, _) =
    support.call(
      context,
      turn,
      turn.token,
      "tool-calls",
      "t",
      support.tool_body("atlas.read", name),
    )
  let during = fn() {
    assert stop(context, session, turn.id) == stopping
    case confirmed_during {
      True -> {
        let assert #(200, _) = confirm(context, turn)
        Nil
      }
      False -> Nil
    }
  }
  let provider = support.provider(sends, support.model, during)
  let asking = Context(..context, provider: Some(provider))
  let assert #(200, _) =
    support.call(
      asking,
      turn,
      turn.token,
      "model-calls",
      "m",
      support.model_body(support.model),
    )
  assert support.count(sends) == 1
  let finish = support.finish_body(name, support.first_sessions(source))
  assert support.call(context, turn, turn.token, "finish", "f", finish)
    == refused
  let assert #(200, _) = confirm(context, turn)
  assert support.states(context, session) == [sessions.Stopped]
  let #(_, body) = support.read(context, session)
  assert !string.contains(body, "\"answer\"")
  assert string.contains(body, "\"settled_micro\":120,\"held_micro\":0")
  let assert Ok(late) = audit.late_events(db, turn.id)
  assert list.is_empty(late) != confirmed_during
  assert list.all(late, fn(event) { !dict.is_empty(event.event.facts) })
}

pub fn a_call_with_an_unknown_outcome_stays_held_after_stop_test() -> Nil {
  use database <- support.with_database
  let context = support.hub(database, None)
  let session = support.fresh("s")
  let turn = support.claimed(context, session)
  let interrupted =
    models.provider(fn(_) {
      assert stop(context, session, turn.id) == stopping
      Error(models.Interrupted(failure: models.Lost("timeout")))
    })
  let assert #(502, _) =
    support.call(
      Context(..context, provider: Some(interrupted)),
      turn,
      turn.token,
      "model-calls",
      "m",
      support.model_body(support.model),
    )
  let assert #(200, _) = confirm(context, turn)
  let #(_, body) = support.read(context, session)
  assert string.contains(body, "\"state\":\"stopped\"")
  assert string.contains(body, "\"settled_micro\":0,\"held_micro\":3039")
}

/// The hub repeats a refused request without the engine, so it must notice the
/// stop itself. The pause of one millisecond keeps the test short.
pub fn a_refused_request_is_not_repeated_after_stop_test() -> Nil {
  let assert Ok(retry) =
    models.retry_policy(
      max_attempts: 3,
      first_pause_ms: 1,
      send_ms: 1000,
      window_ms: 60_000,
    )
  use database <- support.with_database
  let context = Context(..support.hub(database, None), retry:)
  let session = support.fresh("s")
  let turn = support.claimed(context, session)
  let sends = process.new_subject()
  let refusing =
    models.provider(fn(request) {
      process.send(sends, request.request_id)
      assert stop(context, session, turn.id) == stopping
      Error(
        models.Interrupted(failure: models.Refused(
          status: 503,
          wait: models.NotAsked,
        )),
      )
    })
  assert support.call(
      Context(..context, provider: Some(refusing)),
      turn,
      turn.token,
      "model-calls",
      "m",
      support.model_body(support.model),
    )
    == #(502, "{\"error\":\"outcome_unknown\"}")
  assert support.count(sends) == 1
  let assert #(200, _) = confirm(context, turn)
  assert support.states(context, session) == [sessions.Stopped]
  let #(_, body) = support.read(context, session)
  assert string.contains(body, "\"settled_micro\":0,\"held_micro\":3039")
}
