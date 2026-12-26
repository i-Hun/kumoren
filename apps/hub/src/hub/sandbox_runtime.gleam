//// A sandbox is shared by a person's conversations. Its network reports have
//// no team, so only the installation administrator gets this projection.

import audit
import gleam/bool
import gleam/dict
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/time/calendar
import gleam/time/timestamp
import hub/context.{type Context}
import hub/record
import hub/sandbox_record
import people.{type Person}
import pog
import storage

const limit = 50

/// Read only the named actions. A busy unrelated log must not displace the
/// last refusal. Each page is bounded before it leaves the database.
pub fn read(ctx: Context, person: Person) -> Result(Json, storage.Failure) {
  let names = [
    "sandbox.network",
    "sandbox.admit",
    "sandbox.withdraw",
    "sandbox.finish",
  ]
  use pages <- result.try(
    list.try_map(names, fn(name) {
      let filter = audit.Filter(None, Some(name), None, None, None)
      use #(entries, _) <- result.map(audit.latest_actions(
        ctx.db,
        filter,
        below: None,
        limit: limit,
      ))
      list.filter(entries, fn(entry) { entry.action.actor == audit.Engine })
    }),
  )
  let events =
    pages
    |> list.flatten
    |> list.sort(fn(a, b) { int.compare(b.id, a.id) })
    |> list.take(limit)
    |> list.filter_map(event)
  let #(launcher, images, sizes) = case ctx.sandbox {
    None -> #(False, 0, 0)
    Some(box) -> #(
      True,
      list.length(box.offered.images),
      list.length(box.offered.sizes),
    )
  }
  use Nil <- result.map(
    ctx.record(record.action(
      audit.Person(person.id),
      None,
      "sandbox.runtime.read",
      "company",
      audit.Done,
    )),
  )
  json.object([
    #("launcher", json.bool(launcher)),
    #("images", json.int(images)),
    #("sizes", json.int(sizes)),
    #("events", json.preprocessed_array(events)),
  ])
}

/// Legacy host facts can be a digest, a proxy reason or an arbitrary code.
fn destination(action: audit.Action) -> Option(String) {
  use <- bool.guard(
    action.actor != audit.Engine
      || action.name != "sandbox.network"
      || action.outcome != audit.Denied,
    None,
  )
  case dict.get(action.facts, "host") {
    Ok(audit.Code(host)) ->
      case sandbox_record.exact_host(host) {
        True -> Some(host)
        False -> None
      }
    Ok(audit.Number(_)) | Error(Nil) -> None
  }
}

/// Recheck the immutable report itself rather than trusting a browser's host.
pub fn matches(
  tx: pog.Connection,
  id: Int,
  host: String,
) -> Result(Bool, storage.Failure) {
  use entries <- result.map(audit.actions(tx, after: id - 1, limit: 1))
  case entries {
    [entry] if entry.id == id -> destination(entry.action) == Some(host)
    _ -> False
  }
}

type Unknown {
  Unknown
}

fn event(entry: audit.RecordedAction) -> Result(Json, Unknown) {
  let action = entry.action
  use code <- result.try(case action.name, action.outcome {
    "sandbox.network", audit.Denied -> Ok("network_denied")
    "sandbox.admit", audit.Allowed -> Ok("admitted")
    "sandbox.admit", audit.Denied -> Ok("admission_denied")
    "sandbox.withdraw", audit.Done -> Ok("withdrawn")
    "sandbox.withdraw", audit.Denied -> Ok("withdrawal_denied")
    "sandbox.finish", audit.Denied -> Ok("finish_denied")
    _, audit.Unconfirmed | _, audit.Denied | _, audit.Allowed | _, audit.Done ->
      Error(Unknown)
  })
  let operation = case dict.get(action.facts, "operation") {
    Ok(audit.Code(kind))
      if kind == "start"
      || kind == "stop"
      || kind == "command"
      || kind == "state"
    -> Some(kind)
    Ok(audit.Code(_)) | Ok(audit.Number(_)) | Error(Nil) -> None
  }
  let at = timestamp.to_rfc3339(entry.created_at, calendar.utc_offset)
  Ok(
    json.object([
      #("id", json.int(entry.id)),
      #("at", json.string(at)),
      #("code", json.string(code)),
      #("operation", json.nullable(operation, json.string)),
      #("host", json.nullable(destination(action), json.string)),
    ]),
  )
}
