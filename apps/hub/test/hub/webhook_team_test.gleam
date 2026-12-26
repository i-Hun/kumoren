//// Notifications for keys of teams (ADR-0067), and for keys that end with the
//// access of a person.

import api_keys
import gleam/http.{Delete, Put}
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import hub/company_people
import hub/context.{type Context, Context}
import hub/key_support
import hub/operator
import hub/send_support
import hub/support
import hub/webhook/api as webhook_api
import hub/webhook_support
import people
import rights
import webhooks
import wisp/simulate

/// A hub, an administrator, a lead of a team and the name of the team.
fn with_team(run: fn(Context, String, String, String) -> Nil) -> Nil {
  use hub <- send_support.hub(Ok("delivered"))
  let webhooks = Some(webhook_support.settings("hooks.example.com"))
  let context = Context(..support.with_sandboxes(hub.context), webhooks:)
  support.drain(context)
  use admin <- company_people.with_administrator(hub.db)
  let lead = company_people.someone(hub.db, "Lea").id
  let team = company_people.team_of(hub.db, admin, lead)
  let assert Ok(rights.Done) =
    rights.change_role(
      rights.postgres(hub.db),
      scope: "team/" <> team,
      member: lead,
      role: Some(rights.Lead),
      seen: 1,
      person: admin,
    )
  run(context, admin, lead, team)
}

/// What this person hears when they set or remove the address of a key.
fn acts(context: Context, by: String, key: api_keys.Created) -> List(Int) {
  let person = people.Person(id: by, issuer: "i", subject: "s", name: "Someone")
  let url = json.object([#("url", json.string(webhook_support.url))])
  let set = simulate.request(Put, "/") |> simulate.json_body(url)
  [
    webhook_api.turn_on(set, context, person, [key.id]),
    webhook_api.turn_off(simulate.request(Delete, "/"), context, person, [
      key.id,
    ]),
  ]
  |> list.map(fn(response) { response.status })
}

fn listen(context: Context, key: api_keys.Created) -> Nil {
  let assert Some(settings) = context.webhooks
  let assert Ok(_) =
    webhooks.turn_on(
      context.db,
      settings,
      owner: key.id,
      url: webhook_support.url,
    )
  Nil
}

pub fn an_administrator_sets_the_address_of_a_key_of_a_team_test() -> Nil {
  use context, admin, lead, team <- with_team
  let key = key_support.team_key(context, admin, team)
  let ann = company_people.someone(context.db, "Ann").id
  assert acts(context, admin, key) == [200, 204]
  // As with the limit: where the program hears is not the matter of a lead.
  assert acts(context, lead, key) == [404, 404]
  assert acts(context, ann, key) == [404, 404]
  // The address of a person is theirs, also for an administrator.
  let hers = key_support.key(context, ann)
  assert acts(context, admin, hers) == [404, 404]
  assert acts(context, ann, hers) == [200, 204]
  list.each([key, hers], key_support.revoke(context, _))
}

pub fn a_program_with_a_key_of_a_team_hears_of_its_turns_test() -> Nil {
  use context, admin, _, team <- with_team
  let key = key_support.team_key(context, admin, team)
  listen(context, key)
  let path = "teams/" <> team <> "/sessions/orders"
  let turn = key_support.asked_in(context, key, path)
  assert send_support.send(context, turn, "c1", send_support.arguments)
    == send_support.waiting
  assert send_support.wait(context, turn).0 == 200
  assert webhook_support.told(context, key.id)
    == [#("turn.waiting", "orders", turn.id)]
  let list = "keys/" <> key.id <> "/notifications"
  assert key_support.read(context, key, list).0 == 200
  key_support.revoke(context, key)
}

pub fn the_keys_of_a_disabled_person_lose_their_address_test() -> Nil {
  use context, _, _, _ <- with_team
  let ann = company_people.someone(context.db, "Ann").id
  let key = key_support.key(context, ann)
  listen(context, key)
  let assert Ok(_) = operator.run(context.db, operator.Disable(ann))
  assert webhooks.address(context.db, owner: key.id) == Ok(None)
}
