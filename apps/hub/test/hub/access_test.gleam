//// Two people of a company and the local user on one hub: whatever belongs to
//// one of them is absent for the others, on every route.

import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http.{Delete, Get, Post, Put}
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/access
import hub/config
import hub/context.{type Context, Context}
import hub/launcher_setting
import hub/router
import hub/session_api
import hub/support
import identity
import people.{type Person, Person}
import rights
import sessions
import wisp
import wisp/simulate

/// A hub without a sandbox.
fn with_hub(run: fn(Context) -> Nil) -> Nil {
  use db <- support.with_database
  run(Context(..support.hub(db, None), is_active: fn(_) { Ok(True) }))
}

fn someone(name: String) -> Person {
  Person(
    id: support.fresh(name),
    issuer: "https://login.example",
    subject: name,
    name:,
  )
}

/// A message of a signed-in person, in their own sandbox.
fn ask(
  ctx: Context,
  person: Person,
  name: String,
  text: String,
) -> #(Int, String) {
  let response = {
    use id <- access.open_conversation(ctx, person, name)
    let assert Ok(_) =
      ctx.accept_message(id, support.fresh("r"), text, person.id)
    wisp.ok()
  }
  #(response.status, simulate.read_body(response))
}

fn read(ctx: Context, person: Person, name: String) -> #(Int, String) {
  let response = {
    use id <- access.require_conversation(ctx, person, name)
    session_api.read_session(ctx, id, name)
  }
  #(response.status, simulate.read_body(response))
}

fn stop(
  ctx: Context,
  person: Person,
  name: String,
  turn_id: String,
) -> #(Int, String) {
  let response = {
    use id <- access.require_conversation(ctx, person, name)
    session_api.stop_turn(ctx, id, turn_id)
  }
  #(response.status, simulate.read_body(response))
}

fn stored_id(ctx: Context, person: Person, name: String) -> String {
  let found = process.new_subject()
  let _ = {
    use id <- access.require_conversation(ctx, person, name)
    process.send(found, id)
    wisp.ok()
  }
  let assert Ok(id) = process.receive(found, within: 0)
  id
}

/// The turn of the last message of a conversation.
fn turn_of(ctx: Context, session_id: String) -> String {
  let assert Ok(entries) = sessions.read_session(ctx.turns, session_id:)
  let assert Ok(sessions.Entry(turn: Some(turn), ..)) = list.last(entries)
  turn.turn_id
}

/// Leaves no turn behind for other tests.
fn end(ctx: Context, session_id: String) -> Nil {
  let turn_id = turn_of(ctx, session_id)
  let assert Ok(_) = sessions.stop_turn(ctx.turns, session_id:, turn_id:)
  Nil
}

pub fn one_name_is_two_conversations_test() -> Nil {
  use ctx <- with_hub
  let #(ann, bob, name) = #(someone("ann"), someone("bob"), support.fresh("s"))
  assert ask(ctx, ann, name, "private of ann").0 == 200
  // Exactly the answers for a name that nobody uses.
  let unused = support.fresh("s")
  assert read(ctx, bob, name) == read(ctx, bob, unused)
  assert read(ctx, bob, name) == #(404, "{\"error\":\"unknown_session\"}")
  assert ask(ctx, bob, name, "private of bob") == ask(ctx, bob, unused, "x")
  let #(_, of_ann) = read(ctx, ann, name)
  let #(_, of_bob) = read(ctx, bob, name)
  assert string.contains(of_ann, "private of ann")
  assert !string.contains(of_ann, "private of bob")
  assert string.contains(of_bob, "private of bob")
  assert !string.contains(of_bob, "private of ann")
  end(ctx, stored_id(ctx, ann, name))
  end(ctx, stored_id(ctx, bob, name))
  end(ctx, stored_id(ctx, bob, unused))
}

pub fn nobody_reaches_a_conversation_by_its_stored_id_test() -> Nil {
  use ctx <- with_hub
  let #(ann, bob, name) = #(someone("ann"), someone("bob"), support.fresh("s"))
  let assert #(200, _) = ask(ctx, ann, name, "Hello")
  let id = stored_id(ctx, ann, name)
  assert id != name
  let absent = #(404, "{\"error\":\"unknown_session\"}")
  assert read(ctx, bob, id) == absent
  // The API acts as the local user: reading, a message and Stop.
  assert support.read(ctx, id) == absent
  assert support.message(ctx, id, "from outside") == absent
  let path = "/api/v1/sessions/" <> id <> "/turns/" <> turn_of(ctx, id)
  assert support.send(
      ctx,
      support.post(path <> "/stop", support.access_token, "k", []),
    )
    == absent
  end(ctx, id)
}

pub fn a_turn_of_another_person_is_absent_test() -> Nil {
  use ctx <- with_hub
  let #(ann, bob) = #(someone("ann"), someone("bob"))
  let #(name, other) = #(support.fresh("s"), support.fresh("s"))
  let assert #(200, _) = ask(ctx, ann, name, "Hello")
  let assert #(200, _) = ask(ctx, bob, other, "Hello")
  let id = stored_id(ctx, ann, name)
  let turn = turn_of(ctx, id)
  assert support.may_open_stream(ctx, ann, turn) == Ok(Some(id))
  assert support.may_open_stream(ctx, bob, turn) == Ok(None)
  assert support.may_open_stream(ctx, people.local_user, turn) == Ok(None)
  assert support.may_open_stream(ctx, bob, "no-such-turn") == Ok(None)
  // Bob stops nothing of Ann through a conversation of his own.
  assert stop(ctx, bob, other, turn) == stop(ctx, bob, other, "no-such-turn")
  assert support.states(ctx, id) == [sessions.Running]
  end(ctx, id)
  end(ctx, stored_id(ctx, bob, other))
}

pub fn the_local_user_keeps_the_old_conversations_test() -> Nil {
  use ctx <- with_hub
  let name = support.fresh("s")
  // A session without an owner, as every one from before the people.
  let assert Ok(_) = ctx.accept_message(name, "r-1", "old question", "local")
  assert support.read(ctx, name).0 == 200
  assert support.may_open_stream(ctx, people.local_user, turn_of(ctx, name))
    == Ok(Some(name))
  assert read(ctx, someone("bob"), name).0 == 404
  end(ctx, name)
}

/// The name and the key of the sandbox that a claim gives.
fn sandbox_of(body: String) -> #(String, String) {
  let field = fn(name) {
    let assert Ok(value) =
      json.parse(body, decode.at(["sandbox", name], decode.string))
    value
  }
  #(field("name"), field("key"))
}

pub fn each_person_works_in_their_own_sandbox_test() -> Nil {
  use free <- with_hub
  let ctx = support.with_sandboxes(free)
  support.drain(ctx)
  let key = identity.sandbox_key(secret: "test", name: _)
  let claim_for = fn(person: Person, text) {
    let name = support.fresh("s")
    let assert #(200, _) = ask(ctx, person, name, text)
    let #(_, body) = support.claim_until(ctx, text, 1)
    end(ctx, stored_id(ctx, person, name))
    let assert Ok(_) =
      sessions.confirm_stop(ctx.turns, support.text_of(body, "turn_id"), 1)
    sandbox_of(body)
  }
  let bob = someone("bob")
  let of_bob = claim_for(bob, "show me the files")
  let of_local = claim_for(people.local_user, "show me mine")
  assert of_bob == #(bob.id, key(bob.id))
  assert of_local == #("local", key("local"))
  assert of_bob.1 != of_local.1
}

/// The engine tells the agent whose files it finds there.
fn home_in(body: String) -> String {
  let home = decode.at(["sandbox", "home"], decode.string)
  let assert Ok(home) = json.parse(body, home)
  home
}

pub fn a_second_conversation_works_beside_the_first_test() -> Nil {
  use free <- with_hub
  let ctx = support.with_sandboxes(free)
  support.drain(ctx)
  let bob = someone("bob")
  let claim_for = fn(text) {
    let assert #(200, _) = ask(ctx, bob, support.fresh("s"), text)
    support.claim_until(ctx, text, 1).1
  }
  let first = claim_for("count for an hour")
  assert sandbox_of(first).0 == bob.id
  assert home_in(first) == "kept"
  assert string.contains(first, "\"wake\"")

  let second = claim_for("what is in the letter")
  let turn = support.text_of(second, "turn_id")
  let own = sessions.sandbox_operations.turn_name(turn)
  // The key opens this sandbox and not the disk of the person.
  assert sandbox_of(second)
    == #(own, identity.sandbox_key(secret: "test", name: own))
  assert home_in(second) == "main_busy"
  assert !string.contains(second, "\"wake\"")
}

/// A conversation of a second person whose stored sandbox is the one of the
/// local user: an old hub or an installation without sandboxes wrote it.
fn stored_in_the_local_sandbox(ctx: Context) -> #(Context, String) {
  support.drain(ctx)
  let bob = someone("bob")
  let name = support.fresh("s")
  let response = {
    use id <- access.open_conversation(ctx, bob, name)
    let assert Ok(_) =
      ctx.accept_message(id, support.fresh("r"), "show me", "local")
    wisp.ok()
  }
  assert response.status == 200
  #(ctx, stored_id(ctx, bob, name))
}

pub fn a_second_person_gets_no_key_of_the_local_sandbox_test() -> Nil {
  use free <- with_hub
  let #(ctx, id) = stored_in_the_local_sandbox(support.with_sandboxes(free))
  assert support.claim(ctx, support.fresh("claim")) == #(204, "")
  assert support.states(ctx, id) == [sessions.Failed("no_own_sandbox")]
}

/// An old hub claimed the turn and died before it could end it. Its engine
/// asks again with the same key.
pub fn a_replayed_claim_gets_no_key_of_the_local_sandbox_test() -> Nil {
  use free <- with_hub
  let #(ctx, id) = stored_in_the_local_sandbox(support.with_sandboxes(free))
  let key = support.fresh("claim")
  let assert Ok(sessions.Claimed(sandbox_name: "local", ..)) =
    sessions.claim_turn(
      ctx.turns,
      claim_key: key,
      lease_seconds: 900,
      sandboxes: sessions.with_sandboxes,
    )
  assert support.claim(ctx, key) == #(204, "")
  assert support.states(ctx, id) == [sessions.Failed("no_own_sandbox")]
}

/// The hub as `build` puts it together, with the token of its launcher.
pub fn the_key_of_a_claim_opens_the_sandbox_of_the_person_test() -> Nil {
  use db <- support.with_database
  let token = "launcher-0123456789abcdef0123456789abcdef"
  let config =
    config.Config(
      ..support.configuration(),
      launcher: Some(launcher_setting.Launcher(
        "http://launcher",
        token,
        launcher_setting.nothing(),
      )),
    )
  let ctx =
    Context(..context.build(db, config, None), is_active: fn(_) { Ok(True) })
  support.drain(ctx)
  let #(bob, text) = #(someone("bob"), support.fresh("question"))
  let name = support.fresh("s")
  let assert #(200, _) = ask(ctx, bob, name, text)
  let #(_, body) = support.claim_until(ctx, text, 1)
  assert sandbox_of(body)
    == #(bob.id, identity.sandbox_key(secret: token, name: bob.id))
  end(ctx, stored_id(ctx, bob, name))
}

/// A turn whose person left while it waited.
pub fn a_turn_without_a_right_is_never_given_to_an_engine_test() -> Nil {
  use free <- with_hub
  support.drain(free)
  let ctx = Context(..free, is_active: fn(_) { Ok(False) })
  let #(bob, name) = #(someone("bob"), support.fresh("s"))
  let assert #(200, _) = ask(free, bob, name, "Hello")
  assert support.claim(ctx, support.fresh("claim")) == #(204, "")
  let id = stored_id(free, bob, name)
  assert support.states(free, id) == [sessions.Failed("person_not_active")]
}

fn claimed(ctx: Context, person: Person, name: String) -> support.Turn {
  let text = "Question " <> name
  let assert #(200, _) = ask(ctx, person, name, text)
  let #(claim_key, body) = support.claim_until(ctx, text, 1000)
  support.Turn(
    id: support.text_of(body, "turn_id"),
    token: support.text_of(body, "token"),
    claim_key:,
  )
}

/// The engine hears what it hears after Stop, and ends the turn.
pub fn a_running_turn_ends_when_its_person_leaves_test() -> Nil {
  use ctx <- with_hub
  let #(bob, name) = #(someone("bob"), support.fresh("s"))
  let turn = claimed(ctx, bob, name)
  let renew = fn(ctx) { support.call(ctx, turn, turn.token, "renew", "k", []) }
  assert renew(ctx).0 == 200
  let gone = Context(..ctx, is_active: fn(id) { Ok(id != bob.id) })
  assert renew(gone) == #(409, "{\"error\":\"turn_stopped\"}")
  assert support.states(ctx, stored_id(ctx, bob, name)) == [sessions.Stopping]
  let stopped = support.call(gone, turn, turn.token, "stopped", "k", [])
  assert stopped.0 == 200
}

/// A database that is away is not a person who left.
pub fn without_an_answer_the_turn_goes_on_later_test() -> Nil {
  use ctx <- with_hub
  let #(bob, name) = #(someone("bob"), support.fresh("s"))
  let turn = claimed(ctx, bob, name)
  let broken =
    Context(
      ..ctx,
      conversations: context.Conversations(
        ..ctx.conversations,
        open: fn(_, _, _) { Error(rights.TryAgain) },
        find: fn(_, _) { Error(rights.TryAgain) },
        owner: fn(_) { Error(rights.TryAgain) },
        right: fn(_) { Error(rights.TryAgain) },
      ),
    )
  let again = #(503, "{\"error\":\"try_again\"}")
  let silent = fn(_) { Error(people.TryAgain("no answer")) }
  let silent = Context(..ctx, is_active: silent)
  assert support.call(silent, turn, turn.token, "renew", "k", []) == again
  assert support.call(broken, turn, turn.token, "renew", "k", []) == again
  assert read(broken, bob, name) == again
  assert support.read(broken, name) == again
  assert support.may_open_stream(broken, bob, turn.id)
    == Error(access.RightsNotRead(rights.TryAgain))
  let id = stored_id(ctx, bob, name)
  assert support.states(ctx, id) == [sessions.Running]
  end(ctx, id)
}

/// The conversation routes require a caller, even for an unsupported method.
pub fn every_route_asks_who_it_is_test() -> Nil {
  use ctx <- with_hub
  let empty = [#("text", json.string("x"))]
  use #(method, path) <- list.each([
    #(Get, "/api/v1/sessions"),
    #(Put, "/api/v1/sessions/s-1/title"),
    #(Post, "/api/v1/sessions/s-1/messages"),
    #(Get, "/api/v1/sessions/s-1"),
    #(Post, "/api/v1/sessions/s-1/turns/t-1/stop"),
    #(Post, "/api/v1/sessions/s-1/turns/t-1/approvals/a-1"),
    #(Post, "/api/v1/sessions/s-1/turns/t-1/questions/q-1"),
    #(Get, "/api/v1/me"),
  ])
  let request =
    simulate.request(method, path) |> simulate.json_body(json.object(empty))
  assert router.handle(request, ctx).status == 401
  let request = simulate.request(Delete, path)
  assert router.handle(request, ctx).status == 401
}
