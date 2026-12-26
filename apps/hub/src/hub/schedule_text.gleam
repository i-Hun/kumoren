//// What the tool `schedule` says about a trigger, and the id of a new one.

import gleam/bit_array
import gleam/crypto
import gleam/option.{None, Some}
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import hub/send_record
import triggers

/// The same turn and call give the same id, on any hub.
pub fn id(turn_id: String, call_id: String) -> String {
  let key = send_record.request_id(turn_id, call_id)
  let digest = crypto.hash(crypto.Sha256, <<key:utf8>>)
  string.lowercase(bit_array.base16_encode(digest)) |> string.slice(0, 32)
}

fn narrowed(plan: triggers.Plan) -> String {
  case triggers.narrowed_to(plan) {
    Some(#(field, values)) ->
      " whose " <> field <> " is " <> string.join(values, " or ")
    None -> ""
  }
}

/// One trigger of a person, in one or two lines.
pub fn line(trigger: triggers.Trigger) -> String {
  let starts = case
    triggers.expression(trigger.plan),
    triggers.checked_by(trigger.plan)
  {
    Some(#(cron, zone)), _ -> "cron \"" <> cron <> "\" in " <> zone
    None, Some(_) -> "on an event" <> narrowed(trigger.plan)
    None, None -> "once"
  }
  let next = case trigger.paused, trigger.next_at {
    True, _ -> ", paused"
    False, Some(at) ->
      ", next "
      <> timestamp.to_rfc3339(
        timestamp.from_unix_seconds(at),
        calendar.utc_offset,
      )
    False, None -> ""
  }
  let script = case trigger.script {
    Some(script) -> "\n  script: " <> script
    None -> ""
  }
  let report = case trigger.report == triggers.kept {
    True -> ""
    False -> "\n  report: " <> triggers.report_name(trigger.report)
  }
  trigger.id
  <> " \""
  <> trigger.name
  <> "\": "
  <> starts
  <> next
  <> "\n  prompt: "
  <> trigger.prompt
  <> script
  <> report
}
