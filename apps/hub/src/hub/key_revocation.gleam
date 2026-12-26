//// Ends the keys of a person who is shut out, by the command and by the API
//// (ADR-0065). Letting the person in again brings none back.

import api_keys
import audit
import gleam/dict
import gleam/list
import gleam/option.{Some}
import gleam/result
import pog
import storage
import webhooks

/// Revocation, switching off notifications and recording the action go together.
pub type Unrevoked {
  Keys(api_keys.Trouble)
  NotStored(storage.Failure)
}

/// In the transaction that shuts the person out. `by` is who the log names.
pub fn revoke_of(
  tx: pog.Connection,
  person_id: String,
  by by: audit.Actor,
) -> Result(Nil, Unrevoked) {
  // Their own address too: nothing of theirs is told to a program any more.
  use Nil <- result.try(
    webhooks.turn_off(tx, owner: webhooks.person_owner(person_id))
    |> result.map_error(NotStored),
  )
  use revoked <- result.try(
    api_keys.revoke_of(tx, owner: api_keys.Person(person_id))
    |> result.map_error(Keys),
  )
  use id <- list.try_each(revoked)
  use Nil <- result.try(
    webhooks.turn_off(tx, owner: id) |> result.map_error(NotStored),
  )
  // Not `record.action`: the context of the hub ends keys too, and that module
  // needs the context.
  let entry =
    audit.Action(
      actor: by,
      on_behalf_of: Some(person_id),
      name: "key.revoked",
      target: "key/" <> id,
      outcome: audit.Allowed,
      facts: dict.new(),
    )
  audit.record_action(tx, entry) |> result.map_error(NotStored)
}
