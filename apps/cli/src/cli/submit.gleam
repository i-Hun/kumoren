//// One local submission, including any transport retry. Neither a followed
//// turn nor an answer from the hub can supply local paths or hook arguments.

import cli/api
import cli/command.{type Output, type Place}
import cli/config
import cli/exit
import cli/follow
import cli/hub.{type Hub}
import cli/project
import cli/references
import cli/view
import gleam/bit_array
import gleam/bool
import gleam/crypto
import gleam/dynamic/decode
import gleam/io
import gleam/json
import gleam/option.{type Option, None, Some}
import gleam/result
import shellout

type Hook {
  Hook(root: String, program: String)
}

pub fn send(
  hub: Hub,
  place: Place,
  text: String,
  root: Option(String),
  request_key: Option(String),
  model: Option(String),
  then: command.Follow,
  output: Output,
) -> Result(exit.Code, hub.Failure) {
  use message, hook <- prepare(root, text)
  use <- notify(hook, "before-send", "Nothing sent.")
  let key = option.lazy_unwrap(request_key, new_key)
  let chosen = case model {
    Some(model) -> [#("model", json.string(model))]
    None -> []
  }
  let body =
    json.to_string(json.object([#("text", json.string(message)), ..chosen]))
  let headers = [#("idempotency-key", key)]
  let sent = fn() { hub.call(hub, api.Send(place), body, headers) }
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
  use sequence <- result.try(hub.read(
    answer,
    decode.at(["sequence"], decode.int),
    "a stored message",
  ))
  use <- notify(hook, "after-send", "Already sent. Use follow, not send.")
  case then {
    command.Follow -> follow.turn(hub, place, follow.AnswerTo(sequence), output)
    command.NoWait -> {
      case output {
        command.Json -> io.println(answer)
        command.Text -> io.println("Sent.")
      }
      Ok(exit.Success)
    }
  }
}

fn new_key() -> String {
  "cli-" <> bit_array.base16_encode(crypto.strong_random_bytes(16))
}

fn prepare(
  root: Option(String),
  text: String,
  next: fn(String, Option(Hook)) -> Result(exit.Code, hub.Failure),
) -> Result(exit.Code, hub.Failure) {
  case root {
    None -> next(text, None)
    Some(root) ->
      case references.expand(root, text) {
        Ok(message) ->
          next(message, option.map(config.send_hook(), Hook(root, _)))
        Error(why) -> {
          io.println_error(view.clean(references.describe(why)))
          Ok(exit.Refused)
        }
      }
  }
}

fn notify(
  hook: Option(Hook),
  event: String,
  status: String,
  next: fn() -> Result(exit.Code, hub.Failure),
) -> Result(exit.Code, hub.Failure) {
  case hook {
    None -> next()
    Some(Hook(root, program)) -> {
      use <- bool.lazy_guard(!project.trusted_program(root, program), fn() {
        io.println_error("Unsafe KUMONREN_SEND_HOOK. " <> status)
        Ok(exit.Refused)
      })
      // Absolute executables, separate argv, clean environment and no project cwd.
      case
        shellout.command(
          run: "/usr/bin/env",
          with: [
            "-i",
            "PATH=/usr/bin:/bin",
            "/usr/bin/timeout",
            "-k",
            "1s",
            "5s",
            program,
            event,
          ],
          in: "/",
          opt: [],
        )
      {
        Ok(_) -> next()
        Error(_) -> {
          io.println_error(event <> " hook failed. " <> status)
          Ok(exit.Refused)
        }
      }
    }
  }
}
