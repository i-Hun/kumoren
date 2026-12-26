//// Where another program sends an event to a trigger (ADR-0094). It shows no
//// session and no key: the check of the trigger is what lets it in. The event
//// becomes a run, and `hub/trigger_loop` sends it as the person of the trigger.

import gleam/json
import gleam/option.{None, Some}
import gleam/result
import gleam/time/timestamp
import hub/context.{type Context}
import hub/key_answers
import hub/reply
import trigger_events
import wisp.{type Request, type Response}

/// Bytes of an event.
pub const body_limit = 100_000

pub fn receive(
  request: Request,
  context: Context,
  trigger_id: String,
) -> Response {
  case context.event_secret {
    None -> reply.problem("events_off", 404)
    Some(master) -> {
      use body <- wisp.require_bit_array_body(request)
      let event = trigger_events.incoming(trigger_id, request.headers, body)
      let #(now, _) =
        timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
      trigger_events.receive(context.db, master:, event:, now:)
      |> result.map(fn(received) {
        reply.ok([#("run", json.string(word(received)))], 202)
      })
      |> result.map_error(refused)
      |> key_answers.either
    }
  }
}

fn word(received: trigger_events.Received) -> String {
  case received {
    trigger_events.Accepted -> "accepted"
    trigger_events.Repeated -> "repeated"
    trigger_events.Ignored -> "ignored"
  }
}

fn refused(reason: trigger_events.NotReceived) -> Response {
  case reason {
    trigger_events.Unauthorized -> reply.problem("unauthorized", 401)
    trigger_events.TriggerPaused -> reply.problem("trigger_paused", 409)
    trigger_events.NotText -> reply.problem("not_text", 422)
    trigger_events.NotJson -> reply.problem("not_json", 422)
    trigger_events.Busy -> reply.problem("too_many_waiting", 429)
    trigger_events.NotTaken(failure) -> key_answers.not_stored(failure)
  }
}
