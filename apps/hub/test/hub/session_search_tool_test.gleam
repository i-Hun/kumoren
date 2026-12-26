//// The agent searches as the person of the turn, inside its team or outside
//// all teams. A member's conversations are not the conversations of the team.

import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/time/timestamp
import hub/company_people
import hub/context.{type Context}
import hub/delegation_support as turns
import hub/key_support
import hub/send_support
import hub/support.{type Turn}
import hub/team_board_support.{type World} as board
import hub/trigger_loop
import hub/wake_loop
import people
import sessions
import trigger_wakes
import triggers

const denied = #(403, "{\"error\":\"tool_denied\"}")

const query = "{\"query\":\"decision\"}"

fn search(ctx: Context, turn: Turn, arguments: String) -> #(Int, String) {
  support.call(ctx, turn, turn.token, "send", "send", [
    #("call_id", json.string(support.fresh("call"))),
    #("tool", json.string("session_search")),
    #("arguments", json.string(arguments)),
  ])
}

fn names(ctx: Context, turn: Turn, query: String) -> List(String) {
  let args = json.to_string(json.object([#("query", json.string(query))]))
  let content = search(ctx, turn, args) |> send_support.content
  let name = decode.at(["name"], decode.string)
  let assert Ok(found) =
    json.parse(content, decode.at(["matches"], decode.list(name)))
  found
}

fn in_team(
  world: World,
  person: String,
  team: String,
  answer: String,
) -> String {
  let ctx = world.context
  let name = support.fresh("conversation")
  let assert Ok(session) =
    ctx.conversations.open_team(person, team, name, support.fresh("session"))
  let question = support.fresh("question")
  let assert Ok(_) =
    ctx.accept_message(
      session,
      support.fresh("r"),
      question,
      sessions.per_turn_sandbox,
    )
  let #(turn, _) = turns.take(ctx, question)
  turns.finish(ctx, turn, answer)
  name
}

pub fn a_team_agent_only_finds_its_person_in_this_team_test() -> Nil {
  use world <- board.with_world
  let ctx = world.context
  let me = people.local_user.id
  let query = support.fresh("decision")
  let team = in_team(world, me, world.team, query)
  let _ = in_team(world, world.bo.id, world.team, query)
  let other = company_people.team_of(world.db, world.admin, me)
  let _ = in_team(world, me, other, query)
  let own = support.fresh("personal")
  turns.finish(ctx, support.claimed(ctx, own), query)

  let question = support.fresh("question")
  board.say(world, support.fresh("current"), question)
  let #(turn, claim) = turns.take(ctx, question)
  assert list.contains(turns.tools(claim), "session_search")
  assert names(ctx, turn, query) == [team]
  turns.finish(ctx, turn, "done")
  let personal = support.claimed(ctx, support.fresh("current"))
  assert names(ctx, personal, query) == [own]
  turns.finish(ctx, personal, "done")
}

// Public keys can even have the exact shape of a board, scheduled or wake run.
const public_keys = [
  "task-123",
  "trigger-123",
  "wake-123",
  "task-1-0123456789abcdef0123456789abcdef",
  "trigger-0123456789abcdef0123456789abcdef-123",
  "wake-0123456789abcdef0123456789abcdef",
]

fn ask(
  ctx: Context,
  name: String,
  key: String,
  text: String,
) -> #(Int, String) {
  let path = "/api/v1/sessions/" <> name <> "/messages"
  support.send(
    ctx,
    support.post(path, support.access_token, key, [
      #("text", json.string(text)),
    ]),
  )
}

pub fn public_keys_never_take_search_from_the_claim_or_call_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  support.drain(ctx)
  use key <- list.each(public_keys)
  let name = support.fresh("chat")
  let prompt = support.fresh("question")
  assert ask(ctx, name, key, prompt)
    == #(202, "{\"sequence\":1,\"replayed\":false}")
  assert ask(ctx, name, key, prompt)
    == #(202, "{\"sequence\":1,\"replayed\":true}")
  let assert #(409, _) = ask(ctx, name, key, "Different")
  let #(turn, claim) = turns.take(ctx, prompt)
  assert list.contains(turns.tools(claim), "session_search")
  let assert #(200, _) = search(ctx, turn, query)
  turns.finish(ctx, turn, "done")
}

pub fn public_keys_never_hide_finished_turns_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  support.drain(ctx)
  let prompt = support.fresh("decision")
  let expected =
    list.map(public_keys, fn(key) {
      let name = support.fresh("chat")
      let assert #(202, _) = ask(ctx, name, key, prompt)
      let #(turn, _) = turns.take(ctx, prompt)
      turns.finish(ctx, turn, "done")
      name
    })
  let viewer = support.claimed(ctx, support.fresh("reader"))
  assert names(ctx, viewer, prompt) == list.reverse(expected)
  turns.finish(ctx, viewer, "done")
}

pub fn a_trigger_cannot_search_even_when_it_joins_a_claimed_turn_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  support.drain(ctx)
  let name = support.fresh("current")
  let turn = support.claimed(ctx, name)
  let assert #(200, _) = search(ctx, turn, query)
  let #(now, _) =
    timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
  let prompt = support.fresh("automatic")
  let draft =
    triggers.draft(
      None,
      "Report",
      prompt,
      Some(name),
      triggers.once(now - 5),
      None,
      triggers.kept,
    )
  let assert Ok(_) =
    triggers.create(db, person_id: people.local_user.id, draft:, now: now - 9)
  trigger_loop.pass(ctx, now:)
  assert search(ctx, turn, query) == denied
  // Failing the turn sends its unread correction to the next one.
  let assert Ok(_) = sessions.fail_turn(ctx.turns, turn.id, 1, "ended")
  let #(run, claim) = turns.take(ctx, prompt)
  assert !list.contains(turns.tools(claim), "session_search")
  assert search(ctx, run, query) == denied
  turns.finish(ctx, run, "done")
  let viewer = support.claimed(ctx, support.fresh("reader"))
  assert names(ctx, viewer, prompt) == []
  turns.finish(ctx, viewer, "done")
}

pub fn a_background_wake_cannot_search_as_the_person_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  support.drain(ctx)
  let name = support.fresh("conversation")
  turns.finish(ctx, support.claimed(ctx, name), "started")
  let prompt = support.fresh("process")
  let assert Ok(Nil) =
    trigger_wakes.add(db, support.fresh("id"), "local", name, "local", 7, "")
  wake_loop.pass(ctx, fn(_, _, _) { Ok(#(False, "ended", prompt)) })
  let #(turn, claim) = turns.take(ctx, prompt)
  assert !list.contains(turns.tools(claim), "session_search")
  assert search(ctx, turn, query) == denied
  turns.finish(ctx, turn, "done")
  let viewer = support.claimed(ctx, support.fresh("reader"))
  assert names(ctx, viewer, prompt) == []
  turns.finish(ctx, viewer, "done")
}

pub fn a_program_does_not_search_as_the_person_who_made_the_key_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  support.drain(ctx)
  let key = key_support.key(ctx, people.local_user.id)
  let prompt = support.fresh("orders")
  let assert #(202, _) = key_support.say(ctx, key, "orders", prompt)
  let #(turn, claim) = turns.take(ctx, prompt)
  assert !list.contains(turns.tools(claim), "session_search")
  assert search(ctx, turn, query) == denied
  turns.finish(ctx, turn, "done")
}

pub fn the_board_and_its_executors_get_no_search_test() -> Nil {
  use world <- board.with_world
  let lead = turns.lead(world)
  assert !list.contains(turns.tools(lead.claim), "session_search")
  assert search(world.context, lead.turn, query) == denied
  let parts = turns.two()
  assert turns.split(world.context, lead.turn, parts) == send_support.waiting
  list.each(parts, fn(part) {
    let #(turn, claim) = turns.take(world.context, part.title)
    assert !list.contains(turns.tools(claim), "session_search")
    assert search(world.context, turn, query) == denied
    turns.finish(world.context, turn, "done")
  })
  let _ = send_support.content(turns.split(world.context, lead.turn, parts))
  turns.finish(world.context, lead.turn, "done")
}

pub fn a_claim_does_not_let_the_agent_choose_a_person_or_team_test() -> Nil {
  use world <- board.with_world
  let ctx = world.context
  let question = support.fresh("question")
  board.say(world, support.fresh("current"), question)
  let #(turn, _) = turns.take(ctx, question)
  list.each([#("person", world.bo.id), #("team", world.team)], fn(field) {
    let args =
      json.to_string(
        json.object([
          #("query", json.string("decision")),
          #(field.0, json.string(field.1)),
        ]),
      )
    assert search(ctx, turn, args) == #(422, "{\"error\":\"invalid_query\"}")
  })
  board.leave(world, people.local_user.id)
  assert search(ctx, turn, query) == #(409, "{\"error\":\"turn_stopped\"}")
}
