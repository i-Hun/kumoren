//// Watching a turn until it ends or waits for the person. The stream of events
//// gives the reply as it comes. The state is read from the conversation, so
//// nothing depends on when a part of the stream arrives. The terminal and the
//// editor each show it on a screen of their own.

import cli/api
import cli/command.{type Output, type Place}
import cli/conversation.{type Message, type Turn}
import cli/events.{type Event}
import cli/exit
import cli/hub.{type Hub}
import cli/view
import ffi
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

/// Which turn to watch.
pub type Target {
  /// The one that answers the message with this number.
  AnswerTo(sequence: Int)
  /// The one of the latest message.
  Latest
}

type Signal {
  Arrived(Event)
  Ended
}

/// Where what is seen goes.
pub type Screen {
  Screen(
    /// The next text of the reply, as the model wrote it.
    say: fn(String) -> Nil,
    /// One event, as the API wrote it.
    event: fn(String) -> Nil,
    /// Called between two looks at a turn that runs.
    meanwhile: fn(Turn) -> Nil,
  )
}

/// A turn that has ended or waits for the person, the conversation as read with
/// it, and the watch that may go on from there.
pub type Reached {
  Reached(turn: Turn, body: String, watch: Watch)
}

pub opaque type Watch {
  Watch(
    hub: Hub,
    place: Place,
    target: Target,
    screen: Screen,
    turn: Option(String),
    stream: Option(Subject(Signal)),
    /// The number of the last event that was seen.
    after: Int,
    /// The model request whose reply is on the screen, and that reply so far.
    request: Option(String),
    shown: String,
  )
}

/// How long one answer of the hub stays open before the client asks again.
const stream_ms = 600_000

const look_every_ms = 2000

/// Times that the client asks again when the hub is busy or away.
const patience = 30

pub fn watch(hub: Hub, place: Place, target: Target, screen: Screen) -> Watch {
  Watch(hub, place, target, screen, None, None, 0, None, "")
}

/// The same watch for another screen. Its stream is read anew, from the event
/// after the last one that was seen.
pub fn shown_on(watch: Watch, screen: Screen) -> Watch {
  Watch(..watch, screen:, stream: None)
}

/// What of a finished answer the screen has not had.
pub fn unsaid(watch: Watch, answer: String) -> String {
  rest(watch.shown, answer)
}

/// Whether the screen has had text of the reply.
pub fn has_said(watch: Watch) -> Bool {
  watch.shown != ""
}

/// The turn for the terminal.
pub fn turn(
  hub: Hub,
  place: Place,
  target: Target,
  output: Output,
) -> Result(exit.Code, hub.Failure) {
  let screen = terminal(output)
  use reached <- result.map(until_rest(watch(hub, place, target, screen)))
  case reached {
    None -> {
      io.println_error("There is no message to follow.")
      exit.Refused
    }
    Some(reached) -> ended(reached, place, output)
  }
}

fn terminal(output: Output) -> Screen {
  let quiet =
    Screen(say: fn(_) { Nil }, event: fn(_) { Nil }, meanwhile: fn(_) { Nil })
  case output {
    command.Json -> Screen(..quiet, event: io.println)
    command.Text ->
      Screen(..quiet, say: fn(text) { io.print(view.clean(text)) })
  }
}

fn ended(reached: Reached, place: Place, output: Output) -> exit.Code {
  let Reached(turn:, body:, watch:) = reached
  let finish = fn(more) {
    case output {
      command.Json -> io.println(body)
      command.Text ->
        case watch.shown <> more {
          "" -> Nil
          _ -> io.println(view.clean(more))
        }
    }
  }
  case turn.state {
    conversation.Done(answer) -> {
      finish(rest(watch.shown, answer))
      exit.Success
    }
    conversation.Failed(code) -> {
      finish("")
      io.println_error("The turn failed: " <> view.clean(code))
      exit.TurnFailed
    }
    conversation.Stopped -> {
      finish("")
      io.println_error("The turn was stopped.")
      exit.TurnStopped
    }
    conversation.Waiting(Some(card), _) -> {
      finish("")
      io.println_error(view.card(card, place))
      exit.Waiting
    }
    conversation.Waiting(None, Some(question)) -> {
      finish("")
      io.println_error(view.question(question, place))
      exit.Waiting
    }
    conversation.Running
    | conversation.Stopping
    | conversation.Waiting(None, None) -> exit.Waiting
  }
}

/// Watches until the turn ends or waits for the person. `None`: there is no
/// message to follow.
pub fn until_rest(watch: Watch) -> Result(Option(Reached), hub.Failure) {
  use #(body, messages) <- result.try(read(watch.hub, watch.place, patience))
  case found(messages, watch.target) {
    None if messages == [] -> Ok(None)
    None -> {
      process.sleep(500)
      until_rest(watch)
    }
    Some(turn) -> act(of(watch, turn), body, turn)
  }
}

fn found(messages: List(Message), target: Target) -> Option(Turn) {
  case target {
    AnswerTo(sequence) -> conversation.turn_of(messages, sequence)
    Latest ->
      case list.last(messages) {
        Ok(message) -> conversation.turn_of(messages, message.sequence)
        Error(Nil) -> None
      }
  }
}

/// A new turn starts from its first event.
fn of(watch: Watch, turn: Turn) -> Watch {
  case watch.turn == Some(turn.id) {
    True -> watch
    False ->
      Watch(
        ..watch,
        turn: Some(turn.id),
        stream: None,
        after: 0,
        request: None,
        shown: "",
      )
  }
}

fn act(
  watch: Watch,
  body: String,
  turn: Turn,
) -> Result(Option(Reached), hub.Failure) {
  let reached = fn(wait_ms) {
    Ok(Some(Reached(turn, body, drain(watch, wait_ms))))
  }
  case turn.state {
    conversation.Done(_) -> reached(3000)
    conversation.Failed(_)
    | conversation.Stopped
    | conversation.Waiting(Some(_), _)
    | conversation.Waiting(None, Some(_)) -> reached(500)
    conversation.Running
    | conversation.Stopping
    | conversation.Waiting(None, None) -> {
      watch.screen.meanwhile(turn)
      watch |> open |> listen(look_every_ms) |> until_rest
    }
  }
}

/// What the person has not seen of the answer.
fn rest(shown: String, answer: String) -> String {
  case shown {
    "" -> answer
    _ ->
      case string.starts_with(answer, shown) {
        True -> string.drop_start(answer, string.length(shown))
        False -> "\n" <> answer
      }
  }
}

fn read(
  hub: Hub,
  place: Place,
  tries: Int,
) -> Result(#(String, List(Message)), hub.Failure) {
  case hub.call(hub, api.Read(place), "", []) {
    Ok(body) ->
      hub.read(body, conversation.decoder(), "a conversation")
      |> result.map(fn(messages) { #(body, messages) })
    Error(failure) ->
      case tries > 0 && hub.is_passing(failure) {
        True -> {
          process.sleep(look_every_ms)
          read(hub, place, tries - 1)
        }
        False -> Error(failure)
      }
  }
}

fn open(watch: Watch) -> Watch {
  case watch.stream, watch.turn {
    None, Some(turn) -> {
      let signals = process.new_subject()
      let url = watch.hub.url <> api.path(api.Events(turn))
      let headers = case watch.after {
        0 -> hub.headers(watch.hub.auth)
        after -> [
          #("last-event-id", int.to_string(after)),
          ..hub.headers(watch.hub.auth)
        ]
      }
      process.spawn_unlinked(fn() { stream(url, headers, signals) })
      Watch(..watch, stream: Some(signals))
    }
    Some(_), _ | None, None -> watch
  }
}

fn stream(
  url: String,
  headers: List(#(String, String)),
  signals: Subject(Signal),
) -> Nil {
  // A broken or refused stream shows in the next look at the conversation.
  let _ =
    ffi.http_get_stream(
      url:,
      headers:,
      timeout_ms: stream_ms,
      from: <<>>,
      with: fn(kept, _, bytes) {
        let #(arrived, rest) = events.split(<<kept:bits, bytes:bits>>)
        list.each(arrived, fn(event) { process.send(signals, Arrived(event)) })
        rest
      },
    )
  process.send(signals, Ended)
}

/// Shows what arrives, until something happens that changes the turn, or the
/// time is up.
fn listen(watch: Watch, wait_ms: Int) -> Watch {
  case watch.stream {
    None -> {
      process.sleep(wait_ms)
      watch
    }
    Some(signals) ->
      case process.receive(signals, wait_ms) {
        Error(Nil) -> watch
        Ok(Ended) -> {
          process.sleep(look_every_ms)
          Watch(..watch, stream: None)
        }
        Ok(Arrived(event)) -> {
          let watch = show(watch, event)
          case changes_turn(event.kind) {
            True -> watch
            False -> listen(watch, wait_ms)
          }
        }
      }
  }
}

/// Takes the events that still come, for at most `wait_ms` between two.
fn drain(watch: Watch, wait_ms: Int) -> Watch {
  case watch.stream {
    None -> watch
    Some(signals) ->
      case process.receive(signals, wait_ms) {
        Error(Nil) -> watch
        Ok(Ended) -> Watch(..watch, stream: None)
        Ok(Arrived(event)) -> drain(show(watch, event), wait_ms)
      }
  }
}

fn changes_turn(kind: String) -> Bool {
  case kind {
    "approval.requested"
    | "question.asked"
    | "turn.done"
    | "turn.failed"
    | "turn.stopped" -> True
    _ -> False
  }
}

fn show(watch: Watch, event: Event) -> Watch {
  let watch = Watch(..watch, after: event.sequence)
  watch.screen.event(event.data)
  case event.text {
    None -> watch
    Some(text) -> {
      let before = case watch.request == event.request {
        True -> watch.shown
        False -> {
          case watch.shown {
            "" -> Nil
            _ -> watch.screen.say("\n")
          }
          ""
        }
      }
      watch.screen.say(text)
      Watch(..watch, request: event.request, shown: before <> text)
    }
  }
}
