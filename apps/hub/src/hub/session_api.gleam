//// Routes of the user: send a message, stop its turn and read a session.

import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/http/request
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/approval_api
import hub/context.{type Context}
import hub/conversation_activity
import hub/file_api
import hub/mcp/free_call
import hub/message_intake
import hub/person_stop
import hub/question_api
import hub/reply
import hub/steps.{type Trace}
import hub/steps_json
import hub/stored_model
import hub/written_agent
import mcp_plans
import questions
import session_activity
import sessions
import storage
import usage
import wisp.{type Request, type Response}

/// The route has found the session of the person. The header `idempotency-key`
/// makes a repeat known.
pub fn accept_message(
  request: Request,
  context: Context,
  session_id: String,
  sandbox_name: String,
) -> Response {
  let request_key =
    request.get_header(request, "idempotency-key") |> result.unwrap("")
  use body <- wisp.require_json(request)
  let decoder = {
    use text <- decode.field("text", decode.string)
    use agent <- decode.optional_field(
      "agent",
      None,
      decode.optional(decode.string),
    )
    use files <- decode.optional_field("files", [], decode.list(decode.string))
    use model <- decode.optional_field(
      "model",
      None,
      decode.map(decode.string, Some),
    )
    decode.success(#(text, files, agent, model))
  }
  case decode.run(body, decoder) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(#(text, files, agent, model)) -> {
      use text <- file_api.named(context, session_id, text, files)
      accept(context, session_id, sandbox_name, request_key, text, agent, model)
    }
  }
}

/// Stores a message of the person, from whichever door it came. `agent` is the
/// written agent that they choose, `model` the model of a new conversation.
pub fn accept(
  context: Context,
  session_id: String,
  sandbox_name: String,
  request_key: String,
  text: String,
  agent: Option(String),
  model: Option(String),
) -> Response {
  use choose <- written_agent.choose(context, session_id, agent)
  let accepted = case model, context.additional_models, choose {
    None, [], None ->
      context.accept_message(session_id, request_key, text, sandbox_name)
    _, _, _ -> {
      let selection = case model, context.additional_models {
        None, [] -> message_intake.Operator
        _, _ -> message_intake.Interactive(model)
      }
      context.accept_with_choice(
        session_id,
        request_key,
        text,
        sandbox_name,
        message_intake.Choice(selection, choose),
      )
    }
  }
  case accepted {
    Ok(sessions.Accepted(sequence:)) -> receipt(sequence, reply.Applied)
    Ok(sessions.Replayed(sequence:)) -> receipt(sequence, reply.Replayed)
    Error(refusal) -> reply.refuse(refusal)
  }
}

fn receipt(sequence: Int, effect: reply.Effect) -> Response {
  reply.ok([#("sequence", json.int(sequence)), reply.replayed(effect)], 202)
}

pub fn stop_turn(
  context: Context,
  session_id: String,
  turn_id: String,
) -> Response {
  case person_stop.stop_turn(context, session_id, turn_id) {
    Ok(sessions.StopAsked) -> reply.ok(state(sessions.Stopping), 200)
    Ok(sessions.StoppedNow) -> reply.ok(state(sessions.Stopped), 200)
    Error(refusal) -> reply.refuse(refusal)
  }
}

/// The route checked that the person owns this session and its private draft.
pub fn read_session(
  context: Context,
  session_id: String,
  name: String,
) -> Response {
  use entries <- with_session(context, session_id)
  let turns =
    list.map(entries, fn(priced) { priced.entry.turn }) |> option.values
  use model <- with_model(context, session_id, turns)
  case written_agent.of_conversation(context, session_id) {
    Error(_) -> reply.problem("try_again", 503)
    Ok(agent) -> {
      case steps.read(context, turns) {
        Ok(traces) -> {
          use <- seen(context, session_id, entries)
          session(name, agent, model, entries, traces)
        }
        Error(response) -> response
      }
    }
  }
}

/// Records the news of exactly what this read returns as seen, so that the list
/// no longer calls it new.
fn seen(
  context: Context,
  session_id: String,
  entries: List(Priced),
  next: fn() -> Response,
) -> Response {
  case news(entries) {
    None -> next()
    Some(news) ->
      case session_activity.mark_seen(context.db, session_id, news) {
        Ok(Nil) -> next()
        Error(storage.Unavailable) -> reply.problem("try_again", 503)
        Error(storage.Constraint(name:)) -> reply.defect("seen: " <> name)
        Error(storage.Defect(detail:)) -> reply.defect("seen: " <> detail)
      }
  }
}

/// News of the running turn, or of the latest message if none is running.
fn news(entries: List(Priced)) -> Option(String) {
  let turns =
    list.filter_map(entries, fn(priced) {
      option.to_result(priced.entry.turn, Nil)
      |> result.map(fn(turn) { #(priced, turn.turn_id, phase(turn.state)) })
    })
  let running =
    list.find(turns, fn(turn) {
      case turn.2 {
        session_activity.Running
        | session_activity.Waiting
        | session_activity.Stopping -> True
        session_activity.Stopped
        | session_activity.Done
        | session_activity.Failed -> False
      }
    })
  case result.lazy_or(running, fn() { list.last(turns) }) {
    Error(Nil) -> None
    Ok(#(priced, turn_id, phase)) ->
      conversation_activity.news(
        phase,
        turn_id,
        option.map(priced.card, fn(card) { card.question.request_id }),
        option.map(priced.question, fn(question) { question.id }),
      )
  }
}

fn phase(state: sessions.State) -> session_activity.Phase {
  case state {
    sessions.Running -> session_activity.Running
    sessions.Waiting -> session_activity.Waiting
    sessions.Stopping -> session_activity.Stopping
    sessions.Stopped -> session_activity.Stopped
    sessions.Done(..) -> session_activity.Done
    sessions.Failed(_) -> session_activity.Failed
  }
}

/// History stays readable when its model is no longer offered.
fn with_model(
  context: Context,
  session_id: String,
  turns: List(sessions.Turn),
  render: fn(Option(String)) -> Response,
) -> Response {
  case stored_model.with_turns(context.db, session_id, fn() { Ok(turns) }) {
    Ok(name) -> render(name)
    Error(refusal) -> reply.refuse(refusal)
  }
}

/// Reads the messages with their costs and cards for `render`, or answers why
/// it cannot.
fn with_session(
  context: Context,
  session_id: String,
  render: fn(List(Priced)) -> Response,
) -> Response {
  case sessions.read_session(context.turns, session_id:) {
    Error(refusal) -> reply.refuse(refusal)
    Ok(entries) ->
      case with_costs(context, entries) {
        Error(storage.Unavailable) -> reply.problem("try_again", 503)
        Error(storage.Constraint(name:)) -> reply.defect("cost: " <> name)
        Error(storage.Defect(detail:)) -> reply.defect("cost: " <> detail)
        Ok(priced) ->
          case list.try_map(priced, with_card(context, _)) {
            Error(response) -> response
            Ok(priced) -> render(priced)
          }
      }
  }
}

/// A message with what its turn cost and the question that waits for the
/// person.
type Priced {
  Priced(
    entry: sessions.Entry,
    cost: usage.TurnCost,
    card: Option(approval_api.Card),
    question: Option(questions.Question),
    /// When its plan looks again (ADR-0070).
    look: Option(String),
  )
}

fn with_costs(
  context: Context,
  entries: List(sessions.Entry),
) -> Result(List(Priced), storage.Failure) {
  let turn_ids =
    list.filter_map(entries, fn(entry) {
      option.to_result(entry.turn, Nil)
      |> result.map(fn(turn) { turn.turn_id })
    })
  use costs <- result.map(context.turn_costs(turn_ids))
  let costs = dict.from_list(costs)
  use entry <- list.map(entries)
  let cost = case entry.turn {
    None -> Error(Nil)
    Some(turn) -> dict.get(costs, turn.turn_id)
  }
  // Without requests a turn costs nothing.
  Priced(entry, result.unwrap(cost, usage.TurnCost(0, 0)), None, None, None)
}

/// What a waiting turn asks its person: to allow a call, or a question. Or when
/// its plan looks again.
fn with_card(context: Context, priced: Priced) -> Result(Priced, Response) {
  case priced.entry.turn {
    None -> Ok(priced)
    Some(sessions.Turn(turn_id:, state:)) ->
      case state {
        sessions.Waiting -> {
          use card <- result.try(
            approval_api.card(context, turn_id)
            |> result.map_error(reply.approvals_failed),
          )
          use question <- result.try(
            questions.open(context.db, turn_id)
            |> result.map_error(question_api.failed),
          )
          mcp_plans.next_look(context.db, turn_id)
          |> result.map(fn(look) { Priced(..priced, card:, question:, look:) })
          |> result.map_error(free_call.refused)
        }
        sessions.Running
        | sessions.Stopping
        | sessions.Stopped
        | sessions.Done(..)
        | sessions.Failed(_) -> Ok(priced)
      }
  }
}

fn session(
  name: String,
  agent: Option(String),
  model: Option(String),
  entries: List(Priced),
  traces: Dict(String, Trace),
) -> Response {
  let total =
    list.fold(entries, usage.TurnCost(0, 0), fn(total, priced) {
      usage.TurnCost(
        total.settled_micro + priced.cost.settled_micro,
        total.held_micro + priced.cost.held_micro,
      )
    })
  reply.ok(
    [
      #("session_id", json.string(name)),
      #("agent", json.nullable(agent, json.string)),
      #("model", json.nullable(model, json.string)),
      #("messages", json.array(entries, message(_, traces))),
      #("cost", cost(total)),
    ],
    200,
  )
}

fn message(priced: Priced, traces: Dict(String, Trace)) -> json.Json {
  let Priced(entry, spent, card, question, look) = priced
  let asks =
    option.values([
      option.map(card, fn(card) { #("approval", approval_api.to_json(card)) }),
      option.map(question, fn(question) {
        #("question", question_api.card_json(question))
      }),
      option.map(look, fn(time) { #("looks_again_at", json.string(time)) }),
    ])
  json.object([
    #("sequence", json.int(entry.sequence)),
    #("text", json.string(entry.text)),
    #("waiting", json.bool(entry.waiting)),
    #("cancelled", json.bool(entry.correction == Some(sessions.Cancelled))),
    #("correction_read", case entry.correction {
      None | Some(sessions.Cancelled) -> json.null()
      Some(sessions.Read) -> json.bool(True)
      Some(sessions.Unread) -> json.bool(False)
    }),
    #(
      "turn",
      json.nullable(entry.turn, fn(turn) {
        let trace =
          dict.get(traces, turn.turn_id) |> result.unwrap(steps.Trace([], []))
        json.object(
          list.flatten([
            asks,
            [
              #("turn_id", json.string(turn.turn_id)),
              #("cost", cost(spent)),
              ..steps_json.fields(trace)
            ],
            state(turn.state),
          ]),
        )
      }),
    ),
  ])
}

/// `answer` is the JSON text that the hub checked, with its citations.
fn state(state: sessions.State) -> List(#(String, json.Json)) {
  case state {
    sessions.Running -> [#("state", json.string("running"))]
    sessions.Waiting -> [#("state", json.string("waiting"))]
    sessions.Stopping -> [#("state", json.string("stopping"))]
    sessions.Stopped -> [#("state", json.string("stopped"))]
    sessions.Done(answer:, private_draft:) -> [
      #("state", json.string("done")),
      #("answer", json.string(answer)),
      #("private_draft", json.string(private_draft)),
    ]
    sessions.Failed(code:) -> [
      #("state", json.string("failed")),
      #("code", json.string(code)),
    ]
  }
}

/// Microdollars. `held_micro` is counted at the maximum: the price is unknown.
fn cost(spent: usage.TurnCost) -> json.Json {
  json.object([
    #("settled_micro", json.int(spent.settled_micro)),
    #("held_micro", json.int(spent.held_micro)),
  ])
}
