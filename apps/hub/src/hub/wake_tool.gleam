//// A turn can ask to be woken once in its own conversation (ADR-0111).

import audit
import gleam/dict
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import hub/access
import hub/context.{type Context}
import hub/held_call.{type Call}
import hub/record
import hub/reply
import hub/schedule_text
import hub/schedule_tool
import hub/send_reply
import hub/turn_access
import hub/wake_loop
import rights.{type SessionRight}
import trigger_wakes
import wisp.{type Response}

pub const tool = "wake"

/// Both tools are personal, without reports or a program paying. Only a
/// turn on the main disk can leave a process there for the hub to watch.
pub fn offered(
  context: Context,
  session_id: String,
  right: SessionRight,
  sandbox_name: String,
) -> Result(List(String), access.Obstacle) {
  use schedule <- result.map(schedule_tool.offered(
    context,
    session_id,
    right.team,
  ))
  case schedule, context.sandbox {
    [_, ..], Some(box) ->
      case sandbox_name == box.name_of(right.person) {
        True -> list.append(schedule, [tool])
        False -> schedule
      }
    [], _ | _, None -> schedule
  }
}

pub fn run(context: Context, call: Call) -> Response {
  use right <- turn_access.require_claim(context, call.grant)
  case json.parse(call.arguments, arguments()) {
    Error(_) ->
      send_reply.done(
        "not done: give a positive integer process number and optionally a single line of text",
      )
    Ok(#(number, line)) ->
      case access.sandbox(context), context.launcher_token {
        Some(box), Some(token) -> {
          let name = box.name_of(right.person)
          let look = wake_loop.launcher(box.url, token)
          case look(name, number, line) {
            Error(wake_loop.Gone) ->
              send_reply.done("not done: no such process")
            Error(wake_loop.Stopped) ->
              send_reply.done("not done: the sandbox stopped")
            Error(wake_loop.Unavailable) ->
              send_reply.done("not done: could not check the process")
            Ok(_) -> add(context, call, right.person, name, number, line)
          }
        }
        None, _ | _, None -> send_reply.done("not done: no launcher")
      }
  }
}

fn arguments() -> decode.Decoder(#(Int, String)) {
  use number <- decode.field("process", decode.int)
  use line <- decode.optional_field("line", "", decode.string)
  use fields <- decode.then(decode.dict(decode.string, decode.dynamic))
  let valid =
    number > 0
    && number <= 2_147_483_647
    && !string.contains(line, "\n")
    && !string.contains(line, "\u{0000}")
    && list.all(dict.keys(fields), fn(key) { key == "process" || key == "line" })
  case valid {
    True -> decode.success(#(number, line))
    False -> decode.failure(#(0, ""), "a process number and optional line")
  }
}

fn add(
  context: Context,
  call: Call,
  person: String,
  name: String,
  number: Int,
  line: String,
) -> Response {
  let id = schedule_text.id(call.grant.turn_id, call.id)
  case
    trigger_wakes.add(
      context.db,
      id,
      person,
      call.grant.session_id,
      name,
      number,
      line,
    )
  {
    Ok(Nil) -> {
      record.keep(
        context,
        record.action(
          audit.Person(person),
          None,
          "wake.create",
          "wake/" <> id,
          audit.Allowed,
        ),
      )
      let when = case line {
        "" -> " ends."
        _ -> " ends or prints the line."
      }
      send_reply.done(
        "A new turn starts in this conversation when process "
        <> int.to_string(number)
        <> when,
      )
    }
    Error(trigger_wakes.TooMany) ->
      send_reply.done(
        "not done: too many wakes for this person or conversation",
      )
    Error(trigger_wakes.NotStored(failure)) -> {
      wisp.log_warning("wake: " <> string.inspect(failure))
      reply.problem("try_again", 503)
    }
  }
}
