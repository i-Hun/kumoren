//// A person hears of the turns of their own conversations at their own address
//// (ADR-0067), and of nobody else's.

import audit
import gleam/list
import gleam/option.{None, Some}
import hub/company_people
import hub/context.{type Context, Context}
import hub/delegation_support as split
import hub/erase
import hub/split_parts
import hub/support
import hub/team_board_support as board
import hub/webhook/report
import hub/webhook_support
import people
import rights
import sessions
import webhooks

/// A hub, an administrator, a member of a team and the name of the team.
fn with_team(run: fn(Context, String, String, String) -> Nil) -> Nil {
  use db <- support.with_database
  let hub = webhook_support.hub(db, "hooks.example.com")
  let context = support.with_sandboxes(hub)
  use admin <- company_people.with_administrator(db)
  let member = company_people.someone(db, "Mia").id
  let team = company_people.team_of(db, admin, member)
  run(context, admin, member, team)
}

fn listen(context: Context, person: String) -> String {
  let owner = webhooks.person_owner(person)
  let assert Some(settings) = context.webhooks
  let assert Ok(_) =
    webhooks.turn_on(context.db, settings, owner:, url: webhook_support.url)
  owner
}

/// A message whose turn is stopped before an engine takes it, so it has ended.
fn ended(context: Context, session_id: String) -> Nil {
  let assert Ok(_) =
    context.accept_message(
      session_id,
      support.fresh("r"),
      "Hello",
      sessions.per_turn_sandbox,
    )
  let assert Ok([entry]) = sessions.read_session(context.turns, session_id:)
  let assert Some(turn) = entry.turn
  let assert Ok(_) =
    sessions.stop_turn(context.turns, session_id:, turn_id: turn.turn_id)
  Nil
}

fn told(context: Context, owner: String) -> List(#(String, Bool)) {
  let assert Ok(listed) = webhooks.after(context.db, owner:, number: 0)
  list.map(listed, fn(one) {
    let assert webhooks.OfTurn(team:, ..) = one.about
    #(one.event, team != None)
  })
}

fn own(context: Context, person: String) -> String {
  let assert Ok(session_id) =
    rights.open_session(
      rights.postgres(context.db),
      person:,
      name: support.fresh("own"),
      new_id: support.fresh("session"),
    )
  session_id
}

fn with_agent_of(context: Context, person: String, team: String) -> String {
  let assert Ok(session_id) =
    context.conversations.open_team(
      person,
      team,
      support.fresh("team"),
      support.fresh("session"),
    )
  session_id
}

pub fn a_person_hears_of_their_conversations_and_no_others_test() -> Nil {
  use context, admin, member, team <- with_team
  let owner = listen(context, member)
  let others = listen(context, admin)
  ended(context, own(context, member))
  ended(context, with_agent_of(context, member, team))
  assert told(context, owner)
    == [#("turn.stopped", False), #("turn.stopped", True)]
  assert told(context, others) == []
}

/// The conversation stays theirs, but they may not open it any more.
pub fn who_left_a_team_hears_no_more_of_its_agent_test() -> Nil {
  use context, admin, member, team <- with_team
  let owner = listen(context, member)
  let session_id = with_agent_of(context, member, team)
  let assert Ok(rights.Done) =
    rights.change_role(
      rights.postgres(context.db),
      scope: "team/" <> team,
      member:,
      role: None,
      seen: 1,
      person: admin,
    )
  ended(context, session_id)
  assert told(context, owner) == []
}

pub fn an_erasure_takes_the_notices_and_the_address_test() -> Nil {
  use context, _, member, _ <- with_team
  let owner = listen(context, member)
  let gone = own(context, member)
  ended(context, gone)
  ended(context, own(context, member))
  let assert Ok(Nil) =
    erase.conversation(context.db, context.turns, gone, by: audit.Installation)
  assert told(context, owner) == [#("turn.stopped", False)]
  let assert Ok(_) =
    erase.person(context.db, context.turns, member, by: audit.Installation)
  assert told(context, owner) == []
  assert webhooks.address(context.db, owner:) == Ok(None)
}

/// The parts that a lead splits off are no conversations of its person: the end
/// of the lead turn tells them, once.
pub fn the_end_of_a_part_of_a_split_tells_nobody_test() -> Nil {
  use world <- board.with_world
  let turns =
    sessions.postgres_turns_telling(
      world.db,
      turns_per_person: 8,
      tell: report.ended,
    )
  let settings = webhook_support.settings("hooks.example.com")
  let context = Context(..world.context, turns:, webhooks: Some(settings))
  let world = board.World(..world, context:)
  let lead = split.lead(world)
  // The local user is at the token, so their address goes at the end.
  let owner = listen(context, people.local_user.id)
  let seen = list.length(told(context, owner))
  let assert [first, second] as parts = split.two()
  split.splits(context, lead.turn, parts)
  let #(a, _) = split.take(context, first.title)
  let #(b, _) = split.take(context, second.title)
  split.finish(context, a, "One")
  split.finish(context, b, "Two")
  assert list.length(told(context, owner)) == seen
  split_parts.pass(context)
  let #(again, _) = split.take(context, lead.title)
  split.finish(context, again, "Both")
  assert list.drop(told(context, owner), seen) == [#("turn.done", True)]
  assert webhooks.turn_off(context.db, owner:) == Ok(Nil)
}
