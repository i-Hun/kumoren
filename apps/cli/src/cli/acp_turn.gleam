//// One prompt of the editor: the message goes into the conversation of its
//// session, and the turn is watched until it ends. A card of the agent becomes
//// a request of permission. A question ends the prompt, and the next one
//// answers it.

import cli/acp_wire.{type Stop, type Update}
import cli/api
import cli/command.{type Place}
import cli/conversation.{type Card, type Question, type Turn}
import cli/follow.{type Reached, type Watch}
import cli/hub.{type Hub}
import cli/view
import gleam/bit_array
import gleam/bool
import gleam/crypto
import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result

/// What the editor says while a prompt runs.
pub type Signal {
  Cancel
  /// Its choice for a request of permission. `None`: given up.
  Chose(option: Option(String))
}

/// How a prompt reaches the hub and the editor.
pub type Prompt {
  Prompt(
    hub: Hub,
    place: Place,
    model: Option(String),
    tell: fn(Update) -> Nil,
    /// Asks the editor for permission; the choice comes as a `Signal`.
    ask: fn(Card) -> Nil,
    signals: Subject(Signal),
    /// Where the prompt keeps that it was cancelled.
    cancelled: Subject(Nil),
  )
}

/// How it ends. `paused` is the watch of a turn that goes on with the next
/// prompt.
pub type Ended {
  Ended(stop: Result(Stop, Trouble), paused: Option(Watch))
}

/// Why the prompt has no end of its own.
pub type Trouble {
  Trouble(why: String)
}

fn troubled(why: String) -> Ended {
  Ended(Error(Trouble(why)), None)
}

pub fn run(prompt: Prompt, text: String, paused: Option(Watch)) -> Ended {
  case begin(prompt, text, paused) {
    Ok(watch) -> go_on(prompt, watch, [])
    Error(failure) -> troubled(hub.describe(failure))
  }
}

/// Sends the text, or gives it as the answer to the question that waits.
fn begin(
  prompt: Prompt,
  text: String,
  paused: Option(Watch),
) -> Result(Watch, hub.Failure) {
  use messages <- result.try(messages(prompt))
  case conversation.latest_turn(messages) {
    Some(conversation.Turn(id, conversation.Waiting(_, Some(question)))) -> {
      let body = json.to_string(json.object([#("answer", json.string(text))]))
      let operation = api.AnswerQuestion(prompt.place, id, question.id)
      use _ <- result.map(hub.call(prompt.hub, operation, body, []))
      case paused {
        Some(watch) -> follow.shown_on(watch, screen(prompt))
        None -> watch(prompt, follow.Latest)
      }
    }
    Some(conversation.Turn(..)) | None -> {
      use sequence <- result.map(send(prompt, text))
      watch(prompt, follow.AnswerTo(sequence))
    }
  }
}

/// A new conversation has no message yet.
fn messages(prompt: Prompt) -> Result(List(conversation.Message), hub.Failure) {
  case hub.call(prompt.hub, api.Read(prompt.place), "", []) {
    Ok(body) -> hub.read(body, conversation.decoder(), "a conversation")
    Error(failure) ->
      case missing(failure) {
        True -> Ok([])
        False -> Error(failure)
      }
  }
}

fn missing(failure: hub.Failure) -> Bool {
  case failure {
    hub.Denied(status, _) -> status == 404
    hub.SignedOut | hub.Unanswered(_) | hub.Unreadable(_) -> False
  }
}

fn send(prompt: Prompt, text: String) -> Result(Int, hub.Failure) {
  let key = "acp-" <> bit_array.base16_encode(crypto.strong_random_bytes(16))
  let model = case prompt.model {
    Some(model) -> [#("model", json.string(model))]
    None -> []
  }
  let body =
    json.to_string(json.object([#("text", json.string(text)), ..model]))
  let sent = fn() {
    hub.call(prompt.hub, api.Send(prompt.place), body, [
      #("idempotency-key", key),
    ])
  }
  // A repeat with the same key stores nothing twice.
  let first = sent()
  let answer = case first {
    Error(failure) ->
      case hub.is_passing(failure) {
        True -> sent()
        False -> first
      }
    Ok(_) -> first
  }
  use answer <- result.try(answer)
  hub.read(answer, decode.at(["sequence"], decode.int), "a stored message")
}

fn watch(prompt: Prompt, target: follow.Target) -> Watch {
  follow.watch(prompt.hub, prompt.place, target, screen(prompt))
}

fn screen(prompt: Prompt) -> follow.Screen {
  follow.Screen(
    say: fn(text) { prompt.tell(acp_wire.Text(view.clean(text))) },
    event: fn(_) { Nil },
    meanwhile: fn(turn) { heed_cancel(prompt, turn) },
  )
}

fn heed_cancel(prompt: Prompt, turn: Turn) -> Nil {
  case process.receive(prompt.signals, 0) {
    Ok(Cancel) -> stop(prompt, turn.id)
    Ok(Chose(_)) | Error(Nil) -> Nil
  }
}

fn stop(prompt: Prompt, turn_id: String) -> Nil {
  process.send(prompt.cancelled, Nil)
  // The turn says what became of it, so a failure shows there.
  let _ = hub.call(prompt.hub, api.StopTurn(prompt.place, turn_id), "", [])
  Nil
}

/// `decided` are the cards that have an answer already, with whether it was yes.
fn go_on(
  prompt: Prompt,
  watch: Watch,
  decided: List(#(String, Bool)),
) -> Ended {
  case follow.until_rest(watch) {
    Error(failure) -> troubled(hub.describe(failure))
    Ok(None) -> troubled("there is no message to follow")
    Ok(Some(reached)) -> at_rest(prompt, reached, decided)
  }
}

fn at_rest(
  prompt: Prompt,
  reached: Reached,
  decided: List(#(String, Bool)),
) -> Ended {
  let follow.Reached(turn:, watch:, ..) = reached
  let end = fn(stop) {
    let stop = case process.receive(prompt.cancelled, 0) {
      Ok(Nil) -> acp_wire.Cancelled
      Error(Nil) -> stop
    }
    Ended(Ok(stop), None)
  }
  let finished = fn() {
    list.each(decided, fn(card) {
      let #(id, approved) = card
      use <- bool.guard(!approved, Nil)
      prompt.tell(acp_wire.CallState(id, acp_wire.Completed))
    })
  }
  case turn.state {
    conversation.Done(answer) -> {
      case follow.unsaid(watch, answer) {
        "" -> Nil
        more -> prompt.tell(acp_wire.Text(view.clean(more)))
      }
      finished()
      end(acp_wire.EndTurn)
    }
    conversation.Failed(code) ->
      troubled("the turn failed: " <> view.clean(code))
    conversation.Stopped -> end(acp_wire.Cancelled)
    conversation.Waiting(Some(card), _) ->
      case list.key_find(decided, card.id) {
        // The hub has not taken in the answer yet.
        Ok(_) -> {
          process.sleep(500)
          go_on(prompt, watch, decided)
        }
        Error(Nil) -> decide(prompt, watch, turn, card, decided)
      }
    conversation.Waiting(None, Some(question)) -> {
      prompt.tell(acp_wire.Text(asked(question, follow.has_said(watch))))
      Ended(Ok(acp_wire.EndTurn), Some(watch))
    }
    conversation.Running
    | conversation.Stopping
    | conversation.Waiting(None, None) -> go_on(prompt, watch, decided)
  }
}

fn decide(
  prompt: Prompt,
  watch: Watch,
  turn: Turn,
  card: Card,
  decided: List(#(String, Bool)),
) -> Ended {
  prompt.ask(card)
  case process.receive_forever(prompt.signals) {
    Cancel | Chose(None) -> {
      stop(prompt, turn.id)
      prompt.tell(acp_wire.CallState(card.id, acp_wire.Refused))
      go_on(prompt, watch, [#(card.id, False), ..decided])
    }
    Chose(Some(option)) -> {
      // Anything but the yes that was offered refuses.
      let approved = option == acp_wire.allow
      let decision = case approved {
        True -> "approve"
        False -> "deny"
      }
      let body =
        json.to_string(
          json.object([
            #("decision", json.string(decision)),
            #("action_digest", json.string(card.digest)),
          ]),
        )
      let operation = api.DecideCard(prompt.place, turn.id, card.id)
      case hub.call(prompt.hub, operation, body, []) {
        Error(failure) -> troubled(hub.describe(failure))
        Ok(_) -> {
          let state = case approved {
            True -> acp_wire.Running
            False -> acp_wire.Refused
          }
          prompt.tell(acp_wire.CallState(card.id, state))
          go_on(prompt, watch, [#(card.id, approved), ..decided])
        }
      }
    }
  }
}

/// The question as a part of the reply, with what the next prompt does.
fn asked(question: Question, after_text: Bool) -> String {
  let lead = case after_text {
    True -> "\n\n"
    False -> ""
  }
  let options =
    list.map(question.options, fn(option) { "\n- " <> view.clean(option) })
  lead
  <> view.clean(question.text)
  <> list.fold(options, "", fn(all, option) { all <> option })
  <> "\n\nYour next message is the answer."
}
