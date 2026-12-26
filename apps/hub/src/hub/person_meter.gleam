//// The meter of a paid request that a person makes outside a turn, such as
//// writing down a recording: it counts for them and their teams, like a request
//// of a turn, and leaves one action of its name in the log.

import audit
import gleam/dict
import gleam/option.{None}
import gleam/result
import gleam/string
import hub/claimed_meter
import hub/context.{type Context}
import hub/record
import models
import pog
import storage
import wisp

/// `id` is the request, and stands for the turn in the journal of money.
pub fn new(
  context: Context,
  person: String,
  id: String,
  action: String,
) -> models.Meter {
  models.guarded_meter(
    context.db,
    // It belongs to no turn, so nothing can stop it.
    fn(_) { Ok(Nil) },
    claimed_meter.accounts_of(_, person),
    admitted(_, entry(person, id, action, audit.Allowed, [])),
    fn(reason) {
      let facts = [#("reason", audit.Code(reason))]
      record.keep(context, entry(person, id, action, audit.Denied, facts))
    },
    fn(reason) {
      wisp.log_warning("hold of " <> id <> " not returned: " <> reason)
    },
  )
}

/// In the transaction that admits the request.
fn admitted(
  tx: pog.Connection,
  entry: audit.Action,
) -> Result(Nil, models.MeterError) {
  audit.record_action(tx, entry)
  |> result.map_error(fn(failure) {
    case failure {
      storage.Unavailable -> models.meter_unavailable
      storage.Constraint(_) | storage.Defect(_) ->
        models.meter_refused(string.inspect(failure))
    }
  })
}

fn entry(
  person: String,
  id: String,
  action: String,
  outcome: audit.Outcome,
  facts: List(#(String, audit.Fact)),
) -> audit.Action {
  let action =
    record.action(
      audit.Person(person),
      None,
      action,
      "person/" <> person,
      outcome,
    )
  audit.Action(
    ..action,
    facts: dict.from_list([#("request_id", audit.Code(id)), ..facts]),
  )
}
