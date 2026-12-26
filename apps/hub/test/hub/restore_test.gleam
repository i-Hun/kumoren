//// A restored database on a real PostgreSQL: the state of an old backup, and
//// what `restored` leaves of it.

import api_keys
import approvals
import audit
import gleam/erlang/process
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/action_log_support as log
import hub/company_people
import hub/hindsight_stub
import hub/key_support
import hub/mattermost_support
import hub/operator.{Restored, RightsNow, Sandboxes}
import hub/support
import hub/webhook_support
import mattermost
import mcp_hub
import memory
import people
import pog
import rights
import sessions
import simplifile
import storage
import trigger_wakes
import webhooks

fn rights_file(text: String) -> String {
  let path = "build/" <> support.fresh("rights") <> ".tsv"
  let assert Ok(Nil) = simplifile.write(path, text <> "\n")
  path
}

fn now(db: pog.Connection) -> String {
  let assert Ok(text) = operator.run(db, RightsNow)
  text
}

/// The file as it would be if these lines had gone since the backup.
fn without(text: String, gone: fn(String) -> Bool) -> List(String) {
  let assert [header, ..rest] = string.split(text, "\n")
  let assert [_end, ..lines] = list.reverse(rest)
  [header, ..list.filter(list.reverse(lines), fn(line) { !gone(line) })]
}

fn ended(lines: List(String), extra: List(String)) -> String {
  let all = list.append(lines, extra)
  let end = "end\t" <> int.to_string(list.length(all) - 1)
  string.join(list.append(all, [end]), "\n")
}

fn use_it(
  store: approvals.Store,
  id: String,
  turn: String,
) -> Result(Nil, approvals.Refusal) {
  approvals.use_once(
    store,
    request_id: id,
    turn_id: turn,
    tool: "mail.send",
    arguments: "{}",
  )
}

fn ask(store: approvals.Store, id: String, turn: String) -> String {
  let assert Ok(approvals.Waiting(action_digest:)) =
    approvals.request(
      store,
      mode: approvals.AlwaysAsk,
      request_id: id,
      turn_id: turn,
      tool: "mail.send",
      arguments: "{}",
      approvers: ["ann"],
      ttl_seconds: 600,
    )
  action_digest
}

pub fn a_restored_database_is_safe_to_run_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let context = support.hub(db, None)
  support.drain(context)
  let store = rights.postgres(db)
  let persons = people.postgres(db)

  // A signed-in browser, a team role and somebody who was shut out later.
  let assert Ok(people.SignedIn(cookie:, ..)) = people.sign_in_local(persons)
  let ann = company_people.someone(db, "Ann").id
  let bob = company_people.someone(db, "Bob").id
  let team = "team/" <> company_people.team_of(db, admin, ann)
  let other = "team/" <> company_people.team_of(db, admin, bob)

  // A claimed turn with a queued message, and one that waits for a person.
  let waiting = support.fresh("s")
  let waiting_turn = support.claimed(context, waiting)
  let busy = support.fresh("s")
  let turn = support.claimed(context, busy)
  let assert #(202, _) =
    support.send(
      context,
      support.post(
        "/api/v1/sessions/" <> busy <> "/messages",
        support.access_token,
        "queued",
        [#("text", json.string("queued before the backup"))],
      ),
    )

  // Both a command still watched and a message awaiting delivery.
  let wake = support.fresh("wake")
  let fired = support.fresh("wake")
  let assert Ok(Nil) = trigger_wakes.add(db, wake, ann, waiting, ann, 1, "")
  let assert Ok(Nil) = trigger_wakes.add(db, fired, bob, busy, bob, 2, "")
  let assert Ok(Some(_)) = trigger_wakes.fire(db, fired, "ready")

  // An approved yes that nobody used, and an open question.
  let asked = approvals.postgres(db)
  let #(approved, open) = #(support.fresh("r"), support.fresh("r"))
  let digest = ask(asked, approved, turn.id)
  let assert Ok(_) =
    approvals.decide(
      asked,
      request_id: approved,
      person: "ann",
      action_digest: digest,
      decision: approvals.Approve,
    )
  let unanswered = ask(asked, open, waiting_turn.id)
  let assert Ok(Some(question)) = approvals.open_question(db, waiting_turn.id)
  let assert Ok(Nil) =
    storage.transaction(
      db,
      on_failure: fn(_) { sessions.TryAgain },
      run: fn(tx) {
        sessions.wait_claim(tx, waiting_turn.id, 1, Some(question.expires_at))
      },
    )
  assert support.states(context, waiting) == [sessions.Waiting]

  // A post of Mattermost whose answer was not delivered.
  let chat = mattermost.postgres(db)
  let post = support.fresh("post")
  let assert Ok(Nil) = mattermost.accepted(chat, post, "c", "u", ann, busy, 1)

  // A server of MCP that is on.
  let servers = mcp_hub.catalog(db)
  let server = support.fresh("server")
  let assert Ok(_) =
    mcp_hub.publish_server(
      servers,
      scope: "installation",
      name: server,
      body: "{\"url\":\"http://server/mcp\",\"protocol\":\"2026-07-28\",\"key\":\"shared\",\"description\":\"d\",\"tools\":[{\"name\":\"find\",\"description\":\"d\",\"input_schema\":{},\"output_schema\":{\"type\":\"string\"},\"mode\":\"allow\"}]}",
      person: ann,
    )

  // The key of a program, which its owner may have revoked since.
  let key = key_support.key(context, people.local_user.id)
  let hooks = webhook_support.settings("hooks.example.com")
  let assert Ok(_) =
    webhooks.turn_on(db, hooks, owner: key.id, url: webhook_support.url)

  // Since the backup: Ann left the team and Bob was disabled.
  let newer =
    without(now(db), fn(line) {
      line == "role\t" <> team <> "\t" <> ann <> "\tmember"
      || line == "role\t" <> other <> "\t" <> bob <> "\tmember"
    })
  let file =
    rights_file(ended(newer, ["disabled\t" <> bob, "disabled\tnobody-known"]))

  let start = log.mark(db)
  let assert Ok(report) = operator.run(db, Restored(Some(file)))
  assert string.contains(report, "2 roles withdrawn or lowered")
  assert string.contains(report, "1 people disabled")
  assert trigger_wakes.open(db) == Ok([])
  let disabled = log.named(log.after(db, start), "person.disabled")
  assert log.who(log.targeting(disabled, "person/" <> bob))
    == [#("person.disabled", audit.Installation, None, audit.Done)]

  assert api_keys.admit(db, secret: key.secret) == Error(api_keys.KeyRevoked)
  assert webhooks.address(db, owner: key.id) == Ok(None)
  assert people.resume_session(persons, None, cookie:, unattended: False)
    == Error(people.NotSignedIn)
  assert people.is_active(persons, person_id: ann) == Ok(False)
  assert people.is_active(persons, person_id: bob) == Ok(False)
  assert rights.check(store, person: ann, action: rights.Use, scope: team)
    == Error(rights.NotFound)
  let #(status, _) = support.call(context, turn, turn.token, "renew", "k", [])
  assert status == 409
  let #(status, _) = support.claim(context, turn.claim_key)
  assert status == 409
  assert use_it(asked, approved, turn.id) == Error(approvals.Cancelled)
  assert approvals.decide(
      asked,
      request_id: open,
      person: "ann",
      action_digest: unanswered,
      decision: approvals.Approve,
    )
    == Error(approvals.Cancelled)
  assert support.states(context, busy)
    == [sessions.Failed("restored"), sessions.Failed("restored")]
  assert support.states(context, waiting) == [sessions.Failed("restored")]
  let #(status, _) = support.claim(context, support.fresh("claim"))
  assert status == 204
  let assert Ok(pending) = mattermost.pending(chat)
  assert !list.any(pending, fn(message) { message.post_id == post })
  assert mcp_hub.describe_tool(servers, ["installation"], server <> "/find")
    == Error(mcp_hub.NoSuchTool)
  let assert Ok(floor) = mattermost.cursor(chat, support.fresh("channel"))
  assert floor > 0

  // A second run changes nothing.
  let after = now(db)
  assert operator.run(db, Restored(Some(file)))
    == Ok(
      "rights: 0 roles withdrawn or lowered, 0 shares taken back, 0 people disabled\n"
      <> "sign-in: 0 browser sessions ended, 0 people have to sign in again\n"
      <> "api keys: 0 revoked\n"
      <> "notifications: 0 addresses switched off\n"
      <> "triggers: 0 paused\n"
      <> "wakes: 0 ended\n"
      <> "approvals: 0 cancelled\n"
      <> "turns: 0 ended\n"
      <> "sandbox operations: 0 finished\n"
      <> "erasures: 0 done again\n"
      <> "mattermost: 0 link codes deleted, 0 accounts unlinked, 0 posts closed\n"
      <> "mcp servers: 0 switched off, 0 keys of people deleted\n"
      <> "memory index: to be built again",
    )
  assert now(db) == after
  // The floor only ever moves forward.
  let assert Ok(later) = mattermost.cursor(chat, support.fresh("channel"))
  assert later >= floor
  let assert Ok(Nil) = simplifile.delete(file)
  Nil
}

pub fn a_broken_rights_file_changes_nothing_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let ann = company_people.someone(db, "Ann").id
  let team = "team/" <> company_people.team_of(db, admin, ann)
  let assert Ok(people.SignedIn(cookie:, ..)) =
    people.sign_in_local(people.postgres(db))
  let before = now(db)
  let header = "kumonren-rights\t1"
  let broken = [
    "",
    header,
    // Truncated: the end line and the rest are gone.
    string.drop_end(before, 12),
    header <> "\nend\t1",
    header <> "\nrole\t" <> team <> "\t" <> ann <> "\towner\nend\t1",
    header <> "\nrole\t" <> team <> "\t" <> ann <> "\nend\t1",
    header <> "\nrole\t\t" <> ann <> "\tlead\nend\t1",
    header <> "\ngrant\t" <> ann <> "\nend\t1",
    "kumonren-rights\t2\nend\t0",
    header <> "\nend\t0\ndisabled\t" <> ann,
  ]
  list.each(broken, fn(text) {
    let file = rights_file(text)
    let assert Error(_) = operator.run(db, Restored(Some(file)))
    let assert Ok(Nil) = simplifile.delete(file)
  })
  let assert Error(_) = operator.run(db, Restored(Some("build/no-such-file")))
  assert now(db) == before
  let assert Ok(_) =
    people.resume_session(people.postgres(db), None, cookie:, unattended: False)
  Nil
}

pub fn the_rights_of_now_withdraw_nothing_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  let ann = company_people.someone(db, "Ann").id
  let _ = company_people.team_of(db, admin, ann)
  let before = now(db)
  let file = rights_file(before)
  let assert Ok(report) = operator.run(db, Restored(Some(file)))
  assert string.contains(
    report,
    "rights: 0 roles withdrawn or lowered, 0 shares taken back, 0 people disabled",
  )
  assert now(db) == before
  let assert Ok(Nil) = simplifile.delete(file)
  Nil
}

/// The index is newer than the records that came back, or older.
pub fn the_memory_index_is_built_again_test() -> Nil {
  use db <- support.with_database
  let engine = hindsight_stub.finding([], process.new_subject())
  let search = fn() {
    memory.search(
      db,
      engine,
      person: people.local_user.id,
      where: memory.Everywhere,
      query: "anything",
      limit: 5,
    )
  }
  let assert Ok(Some(_)) = memory.rebuild_index(db, engine)
  assert search() == Ok([])
  let assert Ok(_) = operator.run(db, Restored(None))
  assert search() == Error(memory.IndexNotReady)
  assert memory.update_index(db, engine) == Ok(memory.Updated([]))
  assert search() == Ok([])
}

// Mattermost lists a post again when it was edited, so the cursor alone does
// not keep an old one away.
pub fn a_post_from_before_the_restore_is_never_read_test() -> Nil {
  use hub <- mattermost_support.hub
  let assert Ok(_) = operator.run(hub.db, Restored(None))
  let person = mattermost_support.linked(hub)
  let new = mattermost_support.post(person, support.fresh("question"))
  let old =
    mattermost.Post(
      ..mattermost_support.post(person, support.fresh("question")),
      create_at: 1000,
    )
  mattermost_support.pass(hub, person, [old, new])
  assert mattermost.is_handled(hub.store, old.id) == Ok(False)
  assert mattermost.is_handled(hub.store, new.id) == Ok(True)
}

pub fn the_sandboxes_are_named_one_in_a_line_test() -> Nil {
  use db <- support.with_database
  let #(one, two) = #(support.fresh("disk"), support.fresh("disk"))
  list.each([one, two, sessions.per_turn_sandbox], fn(name) {
    let assert Ok(_) =
      sessions.accept_message(
        sessions.postgres(db),
        session_id: support.fresh("s"),
        request_key: "k",
        text: "hello",
        sandbox_name: name,
      )
  })
  let assert Ok(text) = operator.run(db, Sandboxes)
  let lines = string.split(text, "\n")
  assert list.contains(lines, one)
  assert list.contains(lines, two)
  assert !list.contains(lines, sessions.per_turn_sandbox)
}

pub fn the_command_is_read_whole_test() -> Nil {
  assert operator.parse(["sandboxes"]) == Ok(Sandboxes)
  assert operator.parse(["rights-now"]) == Ok(RightsNow)
  assert operator.parse(["restored", "a.tsv"]) == Ok(Restored(Some("a.tsv")))
  assert operator.parse(["restored", "--without-rights"]) == Ok(Restored(None))
  assert operator.parse(["restored", "--without-right"])
    == Error(operator.UnknownCommand(["restored", "--without-right"]))
  assert operator.parse(["restored"])
    == Error(operator.UnknownCommand(["restored"]))
}
