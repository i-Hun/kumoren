//// What each command does.

import cli/acp
import cli/api
import cli/command.{type Command, type Output, type Place}
import cli/config
import cli/conversation.{type Message}
import cli/exit
import cli/follow
import cli/help
import cli/hub.{type Hub}
import cli/sign_in
import cli/submit
import cli/view
import cli/workspace
import gleam/dynamic/decode.{type Decoder}
import gleam/io
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

pub fn run(command: Command) -> exit.Code {
  case command {
    command.Help -> {
      io.println(help.text)
      exit.Success
    }
    command.Login(url, with) ->
      case sign_in.run(url, with) {
        Ok(path) -> {
          io.println("Signed in. Kept in " <> path)
          exit.Success
        }
        Error(failure) -> not_signed(failure)
      }
    command.Logout ->
      case sign_in.out(config.load() |> option.from_result) {
        Ok(Nil) -> {
          io.println("Signed out.")
          exit.Success
        }
        Error(failure) -> not_signed(failure)
      }
    command.Snapshot(root) -> local(workspace.snapshot(root))
    command.Rollback(root, id) -> local(workspace.rollback(root, id))
    command.Send(place, text, project, request_key, model, then, output) -> {
      use hub <- connected
      submit.send(hub, place, text, project, request_key, model, then, output)
    }
    command.Acp(team, model) -> acp.run(team, model)
    command.Watch(place, output) -> {
      use hub <- connected
      follow.turn(hub, place, follow.Latest, output)
    }
    command.Show(place, output) -> {
      use hub <- connected
      show(hub, place, output)
    }
    command.Conversations(cursor, output) -> {
      use hub <- connected
      conversations(hub, cursor, output)
    }
    command.Stop(place, output) -> {
      use hub <- connected
      stop(hub, place, output)
    }
    command.Decide(place, card, digest, decision, output) -> {
      use hub <- connected
      decide(hub, place, card, digest, decision, output)
    }
    command.Answer(place, question, answer, output) -> {
      use hub <- connected
      reply(hub, place, question, answer, output)
    }
    command.Spend(output) -> {
      use hub <- connected
      spend(hub, output)
    }
  }
}

fn local(outcome: Result(String, workspace.Failure)) -> exit.Code {
  case outcome {
    Ok(text) -> {
      io.println(view.clean(text))
      exit.Success
    }
    Error(why) -> {
      io.println_error(view.clean(workspace.describe(why)))
      exit.Refused
    }
  }
}

fn not_signed(failure: sign_in.Failure) -> exit.Code {
  io.println_error(sign_in.describe(failure))
  sign_in.exit_code(failure)
}

fn connected(next: fn(Hub) -> Result(exit.Code, hub.Failure)) -> exit.Code {
  case config.load() {
    Error(missing) -> {
      io.println_error(case missing {
        config.NeverSignedIn -> "Not signed in. Run `kumonren login URL`."
        config.Unusable(path) -> "This file cannot be used: " <> path
        config.NoHome | config.NotKept(..) ->
          "No place for the sign-in: set KUMONREN_CONFIG."
      })
      exit.NotSignedIn
    }
    Ok(found) ->
      case sign_in.safe(found.url) {
        Error(failure) -> not_signed(failure)
        Ok(Nil) ->
          case next(found) {
            Ok(code) -> code
            Error(failure) -> {
              io.println_error(hub.describe(failure))
              hub.exit_code(failure)
            }
          }
      }
  }
}

fn messages(
  hub: Hub,
  place: Place,
) -> Result(#(String, List(Message)), hub.Failure) {
  use body <- result.try(hub.call(hub, api.Read(place), "", []))
  hub.read(body, conversation.decoder(), "a conversation")
  |> result.map(fn(messages) { #(body, messages) })
}

fn show(
  hub: Hub,
  place: Place,
  output: Output,
) -> Result(exit.Code, hub.Failure) {
  use #(body, messages) <- result.map(messages(hub, place))
  case output {
    command.Json -> io.println(body)
    command.Text ->
      list.each(messages, fn(message) { io.println(view.message(message)) })
  }
  exit.Success
}

fn conversations(
  hub: Hub,
  cursor: Option(String),
  output: Output,
) -> Result(exit.Code, hub.Failure) {
  use body <- result.try(hub.call(hub, api.Conversations(cursor), "", []))
  use #(found, next) <- result.map(hub.read(
    body,
    conversation.list_decoder(),
    "the conversations",
  ))
  case output {
    command.Json -> io.println(body)
    command.Text -> {
      list.each(found, fn(one) { io.println(view.listed(one)) })
      case next {
        Some(cursor) ->
          io.println("More: kumonren list --cursor " <> view.clean(cursor))
        None -> Nil
      }
    }
  }
  exit.Success
}

fn stop(
  hub: Hub,
  place: Place,
  output: Output,
) -> Result(exit.Code, hub.Failure) {
  use #(_, messages) <- result.try(messages(hub, place))
  let active =
    list.filter_map(messages, fn(message) {
      case message.turn {
        Some(turn) ->
          case conversation.is_active(turn.state) {
            True -> Ok(turn.id)
            False -> Error(Nil)
          }
        None -> Error(Nil)
      }
    })
  case list.unique(active) {
    [] -> {
      io.println_error("No turn runs in this conversation.")
      Ok(exit.Success)
    }
    turns ->
      list.try_each(turns, fn(turn) {
        hub.call(hub, api.StopTurn(place, turn), "", [])
        |> result.map(printed(_, output, "Stop asked."))
      })
      |> result.replace(exit.Success)
  }
}

fn printed(body: String, output: Output, text: String) -> Nil {
  case output {
    command.Json -> io.println(body)
    command.Text -> io.println(text)
  }
}

/// The turn that waits with this card or question.
fn waiting_turn(
  hub: Hub,
  place: Place,
  asks: fn(conversation.State) -> Bool,
) -> Result(Option(String), hub.Failure) {
  use #(_, messages) <- result.map(messages(hub, place))
  list.find_map(messages, fn(message) {
    case message.turn {
      Some(turn) ->
        case asks(turn.state) {
          True -> Ok(turn.id)
          False -> Error(Nil)
        }
      None -> Error(Nil)
    }
  })
  |> option.from_result
}

fn decide(
  hub: Hub,
  place: Place,
  card: String,
  digest: String,
  decision: command.Decision,
  output: Output,
) -> Result(exit.Code, hub.Failure) {
  let asks = fn(state) {
    case state {
      conversation.Waiting(Some(found), _) -> found.id == card
      conversation.Waiting(None, _)
      | conversation.Running
      | conversation.Stopping
      | conversation.Stopped
      | conversation.Done(..)
      | conversation.Failed(..) -> False
    }
  }
  let #(word, text) = case decision {
    command.Approve -> #("approve", "Allowed once.")
    command.Deny -> #("deny", "Refused.")
  }
  let body =
    json.to_string(
      json.object([
        #("decision", json.string(word)),
        #("action_digest", json.string(digest)),
      ]),
    )
  use turn <- result.try(waiting_turn(hub, place, asks))
  case turn {
    None -> gone("No turn waits for this card.")
    Some(turn) ->
      hub.call(hub, api.DecideCard(place, turn, card), body, [])
      |> result.map(fn(answer) {
        printed(answer, output, text)
        exit.Success
      })
  }
}

fn reply(
  hub: Hub,
  place: Place,
  question: String,
  answer: String,
  output: Output,
) -> Result(exit.Code, hub.Failure) {
  let asks = fn(state) {
    case state {
      conversation.Waiting(_, Some(found)) -> found.id == question
      conversation.Waiting(_, None)
      | conversation.Running
      | conversation.Stopping
      | conversation.Stopped
      | conversation.Done(..)
      | conversation.Failed(..) -> False
    }
  }
  let body = json.to_string(json.object([#("answer", json.string(answer))]))
  use turn <- result.try(waiting_turn(hub, place, asks))
  case turn {
    None -> gone("No turn waits for an answer to this question.")
    Some(turn) ->
      hub.call(hub, api.AnswerQuestion(place, turn, question), body, [])
      |> result.map(fn(stored) {
        printed(stored, output, "Answered.")
        exit.Success
      })
  }
}

fn gone(text: String) -> Result(exit.Code, hub.Failure) {
  io.println_error(text)
  Ok(exit.Refused)
}

type Spent {
  Spent(limit_micro: Option(Int), settled_micro: Int, held_micro: Int)
}

fn spent() -> Decoder(Spent) {
  use limit <- decode.field("limit_micro", decode.optional(decode.int))
  use settled <- decode.field("settled_micro", decode.int)
  use held <- decode.field("held_micro", decode.int)
  decode.success(Spent(limit, settled, held))
}

fn spend(hub: Hub, output: Output) -> Result(exit.Code, hub.Failure) {
  use body <- result.try(hub.call(hub, api.Spend, "", []))
  use found <- result.map(hub.read(body, spent(), "the spend"))
  let text =
    string.join(
      [
        "Spent: " <> view.money(found.settled_micro),
        "Held for unpriced requests: " <> view.money(found.held_micro),
        "Limit: "
          <> case found.limit_micro {
          Some(limit) -> view.money(limit)
          None -> "none"
        },
      ],
      "\n",
    )
  printed(body, output, text)
  exit.Success
}
