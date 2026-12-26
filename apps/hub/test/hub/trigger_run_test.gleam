//// The turn of a run of a trigger is stopped by its person and counts against
//// the limits like any other turn (ADR-0094), on PostgreSQL.

import gleam/erlang/process
import gleam/http
import gleam/option.{type Option, None, Some}
import gleam/string
import gleam/time/timestamp
import hub/company_people
import hub/context.{type Context}
import hub/support.{type Turn}
import hub/trigger_loop
import people
import sessions
import triggers
import usage
import wisp/simulate

fn now() -> Int {
  let #(seconds, _) =
    timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
  seconds
}

/// The run of a trigger of this person that was due, sent and claimed: the
/// trigger, the name of the conversation, the session and the turn.
fn run_of(
  context: Context,
  person: String,
  team: Option(String),
) -> #(String, String, String, Turn) {
  support.drain(context)
  let question = "Which orders are late? " <> support.fresh("run")
  let draft =
    triggers.draft(
      team,
      "Report",
      question,
      None,
      triggers.once(now() - 5),
      None,
      triggers.kept,
    )
  let assert Ok(id) =
    triggers.create(context.db, person_id: person, draft:, now: now() - 9)
  trigger_loop.pass(context, now: now())
  let assert [triggers.Run(outcome: Some(triggers.Sent(name)), ..)] =
    history(context, person, id)
  let assert Ok(session_id) = trigger_loop.heard_in(context, person, team, name)
  let assert Ok([message]) = sessions.read_session(context.turns, session_id:)
  let #(claim_key, body) = support.claim_until(context, message.text, 100)
  let turn =
    support.Turn(
      id: support.text_of(body, "turn_id"),
      token: support.text_of(body, "token"),
      claim_key:,
    )
  #(id, name, session_id, turn)
}

fn history(context: Context, person: String, id: String) -> List(triggers.Run) {
  let assert Ok(runs) = triggers.history(context.db, person_id: person, id:)
  runs
}

fn ask(context: Context, turn: Turn) -> #(Int, String) {
  let body = support.model_body(support.model)
  support.call(context, turn, turn.token, "model-calls", "m", body)
}

/// A hub whose provider reports each request that it gets.
fn with_hub(run: fn(Context, fn() -> Int) -> Nil) -> Nil {
  use db <- support.with_database
  let sends = process.new_subject()
  let provider = support.provider(sends, support.model, fn() { Nil })
  run(support.hub(db, Some(provider)), fn() { support.count(sends) })
}

/// The person presses Stop on the turn of a run, in its conversation at `root`.
fn stop_and_check(
  context: Context,
  root: String,
  session_id: String,
  turn: Turn,
) -> Nil {
  let path = root <> "/turns/" <> turn.id <> "/stop"
  let #(status, body) =
    simulate.request(http.Post, path)
    |> simulate.header("authorization", "Bearer " <> support.access_token)
    |> support.send(context, _)
  assert status == 200
  assert string.contains(body, "\"state\":\"stopping\"")
  let refused = #(409, "{\"error\":\"turn_stopped\"}")
  assert ask(context, turn) == refused
  assert support.call(context, turn, turn.token, "renew", "r", []) == refused
  let assert #(200, _) =
    support.call(context, turn, turn.token, "stopped", "stopped", [])
  assert support.states(context, session_id) == [sessions.Stopped]
}

pub fn a_run_is_stopped_and_stays_in_the_history_test() -> Nil {
  use context, sent <- with_hub
  let person = people.local_user.id
  let #(id, name, session_id, turn) = run_of(context, person, None)
  stop_and_check(context, "/api/v1/sessions/" <> name, session_id, turn)
  trigger_loop.pass(context, now: now())
  let assert [triggers.Run(outcome: Some(triggers.Sent(again)), ..)] =
    history(context, person, id)
  assert again == name
  assert support.states(context, session_id) == [sessions.Stopped]
  assert sent() == 0
}

pub fn a_run_of_a_team_is_stopped_in_the_team_test() -> Nil {
  use context, sent <- with_hub
  let context = support.with_sandboxes(context)
  let person = people.local_user.id
  use admin <- company_people.with_administrator(context.db)
  let team = company_people.team_of(context.db, admin, person)
  let #(_, name, session_id, turn) = run_of(context, person, Some(team))
  let root = "/api/v1/teams/" <> team <> "/sessions/" <> name
  stop_and_check(context, root, session_id, turn)
  assert sent() == 0
}

fn limit(context: Context, account: String) -> Nil {
  let assert Ok(Nil) =
    usage.set_limit(
      usage.postgres(context.db),
      account:,
      period: context.period,
      limit_micro: Some(1),
    )
  Nil
}

pub fn a_run_counts_against_the_limit_of_its_person_test() -> Nil {
  use context, sent <- with_hub
  let person = company_people.someone(context.db, "Pat").id
  limit(context, "person/" <> person)
  let #(_, _, _, turn) = run_of(context, person, None)
  assert ask(context, turn) == #(409, "{\"error\":\"person_limit_reached\"}")
  assert sent() == 0
}

pub fn a_run_of_a_team_counts_against_the_limit_of_the_team_test() -> Nil {
  use context, sent <- with_hub
  let context = support.with_sandboxes(context)
  let person = company_people.someone(context.db, "Tim").id
  use admin <- company_people.with_administrator(context.db)
  let team = company_people.team_of(context.db, admin, person)
  limit(context, "team/" <> team)
  let #(_, _, _, turn) = run_of(context, person, Some(team))
  assert ask(context, turn) == #(409, "{\"error\":\"team_limit_reached\"}")
  assert sent() == 0
}
