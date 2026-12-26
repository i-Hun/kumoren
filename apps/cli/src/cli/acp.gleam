//// The client as an agent of an editor, over the Agent Client Protocol on
//// standard input and output (ADR-0117). One process reads the editor, one
//// runs each prompt, and only this one writes.

import cli/acp_turn
import cli/acp_wire
import cli/command.{Place}
import cli/config
import cli/conversation.{type Card}
import cli/exit
import cli/follow.{type Watch}
import cli/hub.{type Hub}
import cli/sign_in
import cli/view
import ffi
import gleam/bit_array
import gleam/crypto
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{type Subject}
import gleam/io
import gleam/json.{type Json}
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import input

type Inbox {
  Line(String)
  Closed
  Write(String)
  /// A prompt asks for permission.
  Ask(session: String, card: Card, signals: Subject(acp_turn.Signal))
  Finished(session: String, id: Json, ended: acp_turn.Ended)
}

type Session {
  Session(
    /// Where the running prompt hears the editor. `None`: none runs.
    running: Option(Subject(acp_turn.Signal)),
    /// The turn that goes on with the next prompt.
    paused: Option(Watch),
  )
}

type State {
  State(
    inbox: Subject(Inbox),
    team: Option(String),
    model: Option(String),
    sessions: Dict(String, Session),
    /// Requests of permission that the editor has not answered, by number.
    asked: Dict(Int, Subject(acp_turn.Signal)),
    number: Int,
  )
}

/// Serves the editor until it closes standard input.
pub fn run(team: Option(String), model: Option(String)) -> exit.Code {
  ffi.ready_stdio_for_protocol()
  let inbox = process.new_subject()
  process.spawn(fn() { read_lines(inbox) })
  serve(State(inbox, team, model, dict.new(), dict.new(), 1))
  exit.Success
}

fn read_lines(inbox: Subject(Inbox)) -> Nil {
  case input.input("") {
    Ok(line) -> {
      process.send(inbox, Line(line))
      read_lines(inbox)
    }
    Error(Nil) -> process.send(inbox, Closed)
  }
}

fn serve(state: State) -> Nil {
  case process.receive_forever(state.inbox) {
    Closed -> Nil
    Line(line) ->
      case string.trim(line) {
        "" -> serve(state)
        line -> serve(heard(state, acp_wire.read(line)))
      }
    Write(line) -> {
      io.println(line)
      serve(state)
    }
    Ask(session:, card:, signals:) -> {
      io.println(acp_wire.update(
        session,
        acp_wire.Call(card.id, title(card), detail(card)),
      ))
      io.println(acp_wire.permission(
        state.number,
        session,
        card.id,
        title(card),
        detail(card),
      ))
      serve(
        State(
          ..state,
          asked: dict.insert(state.asked, state.number, signals),
          number: state.number + 1,
        ),
      )
    }
    Finished(session:, id:, ended:) -> {
      case ended.stop {
        Ok(stop) -> io.println(acp_wire.answer(id, acp_wire.stopped(stop)))
        Error(trouble) ->
          io.println(acp_wire.error(id, acp_wire.InternalError, trouble.why))
      }
      let sessions =
        dict.insert(state.sessions, session, Session(None, ended.paused))
      serve(State(..state, sessions:))
    }
  }
}

fn title(card: Card) -> String {
  view.clean(card.tool)
}

fn detail(card: Card) -> String {
  let unknown = case card.earlier_outcome_unknown {
    True ->
      "\nAn earlier try of this call has an unknown outcome: it may have been done."
    False -> ""
  }
  view.clean(card.arguments)
  <> "\nExpires at "
  <> view.clean(card.expires_at)
  <> "."
  <> unknown
}

fn heard(state: State, incoming: acp_wire.Incoming) -> State {
  case incoming {
    acp_wire.Unreadable -> {
      io.println(acp_wire.error(
        json.null(),
        acp_wire.ParseError,
        "not a message of JSON-RPC",
      ))
      state
    }
    acp_wire.Answered(number, result) ->
      case dict.get(state.asked, number) {
        Ok(signals) -> {
          process.send(signals, acp_turn.Chose(acp_wire.chosen(result)))
          State(..state, asked: dict.delete(state.asked, number))
        }
        Error(Nil) -> state
      }
    acp_wire.Told("session/cancel", params) -> {
      let running = {
        use id <- option.then(acp_wire.session(params))
        use session <- option.then(
          dict.get(state.sessions, id) |> option.from_result,
        )
        session.running
      }
      case running {
        Some(signals) -> process.send(signals, acp_turn.Cancel)
        None -> Nil
      }
      state
    }
    // A notification that the client does not know needs no answer.
    acp_wire.Told(..) -> state
    acp_wire.Asked(id, method, params) -> asked(state, id, method, params)
  }
}

fn asked(state: State, id: Json, method: String, params: Dynamic) -> State {
  let refuse = fn(code, why) {
    io.println(acp_wire.error(id, code, why))
    state
  }
  case method {
    "initialize" -> {
      io.println(acp_wire.answer(id, acp_wire.initialized()))
      state
    }
    "session/new" ->
      case connected() {
        Error(away) -> refuse(acp_wire.AuthRequired, away.why)
        Ok(_) -> {
          let session =
            "acp-"
            <> string.lowercase(
              bit_array.base16_encode(crypto.strong_random_bytes(12)),
            )
          io.println(acp_wire.answer(id, acp_wire.new_session(session)))
          let sessions =
            dict.insert(state.sessions, session, Session(None, None))
          State(..state, sessions:)
        }
      }
    "session/prompt" -> prompted(state, id, params)
    _ -> refuse(acp_wire.MethodNotFound, "there is no such method")
  }
}

/// A prompt that can start.
type Ready {
  Ready(session: String, paused: Option(Watch), text: String, hub: Hub)
}

/// Why one cannot.
type No {
  No(code: acp_wire.Code, why: String)
}

fn prompted(state: State, id: Json, params: Dynamic) -> State {
  case ready(state, params) {
    Error(No(code, why)) -> {
      io.println(acp_wire.error(id, code, why))
      state
    }
    Ok(Ready(session:, paused:, text:, hub:)) -> {
      let signals = start(state, id, session, hub, text, paused)
      let sessions =
        dict.insert(state.sessions, session, Session(Some(signals), None))
      State(..state, sessions:)
    }
  }
}

fn ready(state: State, params: Dynamic) -> Result(Ready, No) {
  let unknown = No(acp_wire.InvalidParams, "no such session")
  use session <- result.try(
    acp_wire.session(params) |> option.to_result(unknown),
  )
  use known <- result.try(
    dict.get(state.sessions, session) |> result.replace_error(unknown),
  )
  use Nil <- result.try(case known.running {
    Some(_) ->
      Error(No(acp_wire.InvalidParams, "a prompt of this session still runs"))
    None -> Ok(Nil)
  })
  use text <- result.try(
    acp_wire.prompt(params)
    |> result.map_error(fn(wrong) {
      No(acp_wire.InvalidParams, case wrong {
        acp_wire.NotText -> "a prompt takes text, files and links"
        acp_wire.Empty -> "the prompt is empty"
      })
    }),
  )
  use hub <- result.map(
    connected()
    |> result.map_error(fn(away) { No(acp_wire.AuthRequired, away.why) }),
  )
  Ready(session:, paused: known.paused, text:, hub:)
}

/// Why there is no signed-in hub.
type Away {
  Away(why: String)
}

fn connected() -> Result(Hub, Away) {
  let signed = Away("Run `kumonren login URL` in a terminal first")
  use hub <- result.try(config.load() |> result.replace_error(signed))
  sign_in.safe(hub.url)
  |> result.map_error(fn(failure) { Away(sign_in.describe(failure)) })
  |> result.replace(hub)
}

/// Runs a prompt in a process of its own and gives where it hears the editor.
fn start(
  state: State,
  id: Json,
  session: String,
  hub: Hub,
  text: String,
  paused: Option(Watch),
) -> Subject(acp_turn.Signal) {
  let inbox = state.inbox
  let ready = process.new_subject()
  process.spawn(fn() {
    let signals = process.new_subject()
    process.send(ready, signals)
    let prompt =
      acp_turn.Prompt(
        hub:,
        place: Place(state.team, session),
        model: state.model,
        tell: fn(update) {
          process.send(inbox, Write(acp_wire.update(session, update)))
        },
        ask: fn(card) { process.send(inbox, Ask(session, card, signals)) },
        signals:,
        cancelled: process.new_subject(),
      )
    let ended = acp_turn.run(prompt, text, paused)
    process.send(inbox, Finished(session, id, ended))
  })
  process.receive_forever(ready)
}
