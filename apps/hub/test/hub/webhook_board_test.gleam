//// Programs of a team hear how the cards of its board went (ADR-0067): from a
//// card of the board to the list of the notices of a key.

import api_keys
import gleam/erlang/process
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/company_people
import hub/context.{type Context}
import hub/key_support
import hub/support
import hub/team_board/settle
import hub/team_board_support.{type World, World} as team
import hub/webhook_support
import people
import rights
import storage
import webhooks

/// A team with a board in a hub that tells programs, and a key of the team.
fn with_team(run: fn(World, api_keys.Created) -> Nil) -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let context =
    support.with_sandboxes(webhook_support.hub(db, "hooks.example.com"))
  support.drain(context)
  let name = company_people.team_of(db, admin, people.local_user.id)
  let bo = company_people.someone(db, "Bo")
  let assert Ok(rights.Done) =
    rights.change_role(
      rights.postgres(db),
      scope: "team/" <> name,
      member: bo.id,
      role: Some(rights.Member),
      seen: 0,
      person: admin,
    )
  let key = key_support.team_key(context, admin, name)
  listen(context, key)
  run(World(context:, db:, admin:, team: name, bo:), key)
  key_support.revoke(context, key)
  support.drain(context)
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

/// A card of Bo, which Bo has done.
fn closed_by_bo(world: World) -> String {
  let card = team.added(world, "Call the bank", world.bo.id)
  let assert #(200, _) = team.act_as(world, world.bo, card, "start", team.at(0))
  let assert #(200, _) =
    team.act_as(world, world.bo, card, "finish", team.at(1))
  card
}

pub fn the_key_of_a_team_hears_that_a_card_is_done_test() -> Nil {
  use world, key <- with_team
  let card = closed_by_bo(world)
  assert webhook_support.told_of_cards(world.context, key.id)
    == [#("task.done", card, 1)]
  // No text of the card goes with it.
  let path = "keys/" <> key.id <> "/notifications"
  let list = key_support.read(world.context, key, path).1
  assert !string.contains(list, "bank")
}

/// Only what belongs to the team hears of its board.
pub fn the_key_of_a_person_hears_nothing_of_a_card_test() -> Nil {
  use world, key <- with_team
  let of_bo = key_support.key(world.context, world.bo.id)
  listen(world.context, of_bo)
  let card = closed_by_bo(world)
  assert list.length(webhook_support.told_of_cards(world.context, key.id)) == 1
  assert webhook_support.told_of_cards(world.context, of_bo.id) == []
  assert card != ""
  key_support.revoke(world.context, of_bo)
}

pub fn a_card_of_the_agent_is_told_when_it_waits_and_is_accepted_test() -> Nil {
  use world, key <- with_team
  let title = support.fresh("Orders")
  let card = team.added(world, title, "agent")
  let assert #(200, _) = team.act(world, card, "start", team.at(0))
  let #(turn, _) = team.engine_takes(world, title)
  assert webhook_support.told_of_cards(world.context, key.id) == []
  team.complete(world, turn, "Twelve")
  settle.pass(world.context)
  assert team.status(world, card) == "review"
  let assert #(200, _) = team.act(world, card, "accept", team.at(1))
  assert webhook_support.told_of_cards(world.context, key.id)
    == [#("task.review", card, 1), #("task.done", card, 1)]
}

/// A key that ended by its age keeps its address until somebody removes it.
pub fn an_expired_key_of_a_team_hears_of_no_card_test() -> Nil {
  use world, _ <- with_team
  let short = expiring(world)
  listen(world.context, short)
  process.sleep(1100)
  let _ = closed_by_bo(world)
  assert webhook_support.told_of_cards(world.context, short.id) == []
  let assert Ok(_) = api_keys.revoke(world.db, key_id: short.id)
  Nil
}

/// A key of the team that ends after a second.
fn expiring(world: World) -> api_keys.Created {
  let assert Ok(created) = {
    use tx <- storage.transaction(world.db, on_failure: fn(_) {
      api_keys.CreateTrouble(api_keys.TryAgain)
    })
    api_keys.create(
      tx,
      owner: api_keys.Team(world.team),
      request_key: support.fresh("k"),
      name: "Short",
      team: Some(world.team),
      agent: None,
      seconds: 1,
    )
  }
  created
}
