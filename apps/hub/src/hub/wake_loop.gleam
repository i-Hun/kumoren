//// One-shot watches of background commands (ADR-0111). The first message
//// committed wins, so competing hubs and retries send the same text and key.

import agent_loop
import audit
import ffi
import gleam/bit_array
import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/guard
import hub/launcher_setting.{type Launcher}
import hub/message_intake
import hub/record
import hub/trigger_loop
import sessions
import storage
import trigger_wakes.{type Wake}
import wisp

const every_ms = 3000

const day_seconds = 86_400

/// Sandbox, process and literal line. A successful look gives the match,
/// status and latest output, without consuming it.
pub type Look =
  fn(String, Int, String) -> Result(#(Bool, String, String), LookError)

pub type LookError {
  Gone
  Stopped
  Unavailable
}

/// A command with administrator credentials must not reset the host list.
pub fn launcher(url: String, token: String) -> Look {
  fn(name, number, line) {
    let body =
      json.object([
        #("command", json.string(agent_loop.look_command(number, line))),
        #("timeout_seconds", json.int(5)),
      ])
      |> json.to_string
      |> bit_array.from_string
    case
      ffi.http_post(
        url: url <> "/v1/sandboxes/" <> name <> "/looks",
        headers: [#("authorization", "Bearer " <> token)],
        content_type: "application/json",
        body:,
        timeout_ms: 10_000,
      )
    {
      Ok(#(200, _, reply)) -> parse(reply)
      Ok(#(409, _, reply)) ->
        case json.parse_bits(reply, decode.at(["error"], decode.string)) {
          Ok("not_running") -> Error(Stopped)
          _ -> Error(Unavailable)
        }
      Ok(_) | Error(_) -> Error(Unavailable)
    }
  }
}

fn parse(reply: BitArray) -> Result(#(Bool, String, String), LookError) {
  let decoder = {
    use code <- decode.field("exit_code", decode.int)
    use timed_out <- decode.field("timed_out", decode.bool)
    use cut <- decode.field("cut", decode.bool)
    use text <- decode.field("output", decode.string)
    decode.success(#(code, timed_out || cut, text))
  }
  case json.parse_bits(reply, decoder) {
    Ok(#(0, False, text)) ->
      agent_loop.parse_look(text) |> result.replace_error(Unavailable)
    Ok(#(code, False, _)) if code == agent_loop.no_process -> Error(Gone)
    Ok(_) | Error(_) -> Error(Unavailable)
  }
}

pub fn supervised(
  context: Context,
  settings: Launcher,
) -> supervision.ChildSpecification(Nil) {
  let look = launcher(settings.url, settings.token)
  supervision.worker(fn() {
    actor.new_with_initialiser(1000, fn(tick: Subject(Nil)) {
      process.send_after(tick, every_ms, Nil)
      actor.initialised(tick) |> Ok
    })
    |> actor.on_message(fn(tick, _) {
      guard.run("wakes not checked", fn() { pass(context, look) })
      process.send_after(tick, every_ms, Nil)
      actor.continue(tick)
    })
    |> actor.start
  })
}

pub fn pass(context: Context, look: Look) -> Nil {
  case trigger_wakes.open(context.db) {
    Error(failure) -> report(failure)
    Ok(wakes) -> list.each(wakes, check(context, look, _))
  }
}

pub fn check(context: Context, look: Look, wake: Wake) -> Nil {
  case trigger_wakes.check(context.db, wake.id) {
    Error(failure) -> report(failure)
    Ok(False) -> Nil
    Ok(True) ->
      case wake.message {
        Some(text) -> deliver(context, wake, text)
        None -> watch(context, look, wake)
      }
  }
}

fn watch(context: Context, look: Look, wake: Wake) -> Nil {
  case message(wake, look) {
    None -> Nil
    Some(text) ->
      case trigger_wakes.fire(context.db, wake.id, text) {
        Error(failure) -> report(failure)
        Ok(None) -> Nil
        Ok(Some(kept)) -> deliver(context, wake, kept)
      }
  }
}

fn message(wake: Wake, look: Look) -> Option(String) {
  let name = "process " <> int.to_string(wake.process)
  case look(wake.sandbox_name, wake.process, wake.line) {
    Ok(#(True, _, output)) -> Some(woken(name <> " printed the line", output))
    Ok(#(False, state, output)) if state != "running" ->
      Some(woken(name <> " ended: " <> state, output))
    Error(Gone) -> Some(woken(name <> " is gone", ""))
    Error(Stopped) ->
      Some(woken("the sandbox stopped, " <> name <> " is lost", ""))
    Ok(_) | Error(Unavailable) ->
      case wake.age_seconds >= day_seconds {
        True ->
          Some(woken(name <> " still runs; nothing happened in 24 hours", ""))
        False -> None
      }
  }
}

fn woken(reason: String, output: String) -> String {
  let head = "(Woken: " <> reason <> "."
  case output {
    "" -> head <> ")"
    _ -> trigger_loop.with_data(head, string.replace(output, "\u{0000}", "�"))
  }
}

fn deliver(context: Context, wake: Wake, text: String) -> Nil {
  case trigger_loop.may_start(context, wake.person_id) {
    Error(trigger_loop.Later) -> Nil
    Error(trigger_loop.Paused(code)) | Error(trigger_loop.Never(code)) ->
      end(context, wake, code, audit.Denied)
    Ok(Nil) ->
      case trigger_wakes.open_for_delivery(context.db, wake.id) {
        Error(failure) -> report(failure)
        Ok(False) -> Nil
        Ok(True) -> accept(context, wake, text)
      }
  }
}

fn accept(context: Context, wake: Wake, text: String) -> Nil {
  case
    context.accept_with_choice(
      wake.session_id,
      "wake-" <> wake.id,
      text,
      wake.sandbox_name,
      message_intake.Choice(message_intake.Existing, None, None),
    )
  {
    Ok(_) -> end(context, wake, "sent", audit.Allowed)
    Error(refusal) ->
      case refusal == sessions.TryAgain {
        True -> Nil
        False -> end(context, wake, "not_accepted", audit.Denied)
      }
  }
}

fn end(
  context: Context,
  wake: Wake,
  outcome: String,
  decision: audit.Outcome,
) -> Nil {
  record.keep(
    context,
    record.action(
      audit.Engine,
      Some(wake.person_id),
      "wake.run",
      "wake/" <> wake.id,
      decision,
    ),
  )
  case trigger_wakes.end(context.db, wake.id, outcome) {
    Ok(Nil) -> Nil
    Error(failure) -> report(failure)
  }
}

fn report(failure: storage.Failure) -> Nil {
  wisp.log_warning("wake: " <> string.inspect(failure))
}
