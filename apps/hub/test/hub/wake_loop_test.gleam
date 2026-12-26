//// The engine need not be alive while a wake waits, nor the same hub on a retry.

import audit
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import history
import hub/action_log_support
import hub/context.{type Context, Context}
import hub/erase
import hub/memory_consent
import hub/session_api
import hub/support
import hub/wake_loop
import people
import sessions
import trigger_erasure
import trigger_wakes

fn add(context: Context, session: String) -> String {
  let id = support.fresh("wake")
  let assert Ok(Nil) =
    trigger_wakes.add(context.db, id, "local", session, "local", 7, "ready")
  id
}

fn waiting(run: fn(Context, String, String) -> Nil) -> Nil {
  use db <- support.with_database
  let context = support.with_sandboxes(support.hub(db, None))
  support.drain(context)
  let session = support.fresh("conversation")
  let turn = support.claimed(context, session)
  let assert Ok(_) = sessions.fail_turn(context.turns, turn.id, 1, "finished")
  run(context, session, add(context, session))
}

fn pending(context: Context, id: String) -> List(trigger_wakes.Wake) {
  let assert Ok(wakes) = trigger_wakes.open(context.db)
  list.filter(wakes, fn(wake) { wake.id == id })
}

fn sent(context: Context, session: String, id: String) -> String {
  assert pending(context, id) == []
  let assert Ok([_, sessions.Entry(text:, turn: Some(turn), ..)]) =
    sessions.read_session(context.turns, session)
  assert turn.state == sessions.Running
  let assert [entry] =
    action_log_support.after(context.db, 0)
    |> action_log_support.targeting("wake/" <> id)
  assert entry.action.name == "wake.run"
  assert entry.action.outcome == audit.Allowed
  text
}

pub fn an_end_starts_one_turn_with_outside_data_test() -> Nil {
  use context, session, id <- waiting
  let look = fn(_, _, _) { Ok(#(False, "ended with exit code 0", "result")) }
  wake_loop.pass(context, look)
  wake_loop.pass(context, look)
  let text = sent(context, session, id)
  assert text
    == "(Woken: process 7 ended: ended with exit code 0. "
    <> history.outside_data_opening
    <> "\n\nresult"
  assert memory_consent.brings_outside(text)
}

pub fn a_running_process_waits_for_a_match_and_wakes_once_test() -> Nil {
  use context, session, id <- waiting
  wake_loop.pass(context, fn(_, _, _) { Ok(#(False, "running", "not yet")) })
  wake_loop.pass(context, fn(_, _, _) { Error(wake_loop.Unavailable) })
  assert support.states(context, session) == [sessions.Failed("finished")]
  let look = fn(name, number, line) {
    assert #(name, number, line) == #("local", 7, "ready")
    Ok(#(True, "running", "ready\n"))
  }
  wake_loop.pass(context, look)
  wake_loop.pass(context, look)
  let text = sent(context, session, id)
  assert string.starts_with(text, "(Woken: process 7 printed the line. ")
  assert string.ends_with(text, history.outside_data_opening <> "\n\nready\n")
}

pub fn a_restart_after_losing_the_receipt_replays_the_kept_text_test() -> Nil {
  use context, session, id <- waiting
  let lost =
    Context(
      ..context,
      accept_with_choice: fn(target, key, text, sandbox, choice) {
        assert key == "wake-" <> id
        let assert Ok(sessions.Accepted(2)) =
          context.accept_with_choice(target, key, text, sandbox, choice)
        Error(sessions.TryAgain)
      },
    )
  wake_loop.pass(lost, fn(_, _, _) { Ok(#(True, "running", "ready")) })
  let assert [wake] = pending(context, id)
  let assert Some(first) = wake.message
  let again =
    Context(
      ..context,
      accept_with_choice: fn(target, key, text, sandbox, choice) {
        assert text == first
        let receipt =
          context.accept_with_choice(target, key, text, sandbox, choice)
        assert receipt == Ok(sessions.Replayed(2))
        receipt
      },
    )
  wake_loop.pass(again, fn(_, _, _) { panic as "already fired" })
  assert sent(context, session, id) == first
}

pub fn stopped_sandbox_and_missing_process_each_wake_once_test() -> Nil {
  use reason, expected <- each_loss
  use context, session, id <- waiting
  let look = fn(_, _, _) { Error(reason) }
  wake_loop.pass(context, look)
  wake_loop.pass(context, look)
  assert sent(context, session, id) == "(Woken: " <> expected <> ".)"
}

fn each_loss(run: fn(wake_loop.LookError, String) -> Nil) -> Nil {
  run(wake_loop.Stopped, "the sandbox stopped, process 7 is lost")
  run(wake_loop.Gone, "process 7 is gone")
}

pub fn after_a_day_even_a_failed_look_ends_the_wait_test() -> Nil {
  use reply <- list.each([
    Ok(#(False, "running", "")),
    Error(wake_loop.Unavailable),
  ])
  use context, session, id <- waiting
  let assert [wake] = pending(context, id)
  let old = trigger_wakes.Wake(..wake, age_seconds: 86_401)
  wake_loop.check(context, fn(_, _, _) { reply }, old)
  assert sent(context, session, id)
    == "(Woken: process 7 still runs; nothing happened in 24 hours.)"
}

pub fn stop_while_checking_permission_prevents_delivery_test() -> Nil {
  use db <- support.with_database
  let context = support.with_sandboxes(support.hub(db, None))
  let session = support.fresh("s")
  let assert #(202, _) = support.message(context, session, "build")
  let assert Ok([sessions.Entry(turn: Some(turn), ..)]) =
    sessions.read_session(context.turns, session)
  let id = add(context, session)
  let during =
    Context(..context, may_start: fn(_) {
      let assert [trigger_wakes.Wake(message: Some(_), ..)] =
        pending(context, id)
      assert session_api.stop_turn(context, session, turn.turn_id).status == 200
      Ok(people.MayStart)
    })
  wake_loop.pass(during, fn(_, _, _) { Error(wake_loop.Gone) })
  assert support.states(context, session) == [sessions.Stopped]
  assert pending(context, id) == []
}

pub fn an_erased_wake_does_not_follow_a_reused_session_name_test() -> Nil {
  use context, session, id <- waiting
  let during =
    Context(..context, may_start: fn(_) {
      let assert [trigger_wakes.Wake(message: Some(_), ..)] =
        pending(context, id)
      let assert Ok(Nil) =
        erase.conversation(
          context.db,
          context.turns,
          session,
          audit.Installation,
        )
      let assert Ok(sessions.Accepted(1)) =
        context.accept_message(session, "new", "new chat", "local")
      Ok(people.MayStart)
    })
  wake_loop.pass(during, fn(_, _, _) { Error(wake_loop.Gone) })
  let assert Ok([sessions.Entry(text: "new chat", ..)]) =
    sessions.read_session(context.turns, session)
  assert pending(context, id) == []
}

pub fn erasure_at_inbox_entry_does_not_recreate_a_conversation_test() -> Nil {
  use context, session, id <- waiting
  let during =
    Context(
      ..context,
      accept_with_choice: fn(target, key, text, sandbox, choice) {
        let assert Ok(Nil) =
          erase.conversation(
            context.db,
            context.turns,
            session,
            audit.Installation,
          )
        context.accept_with_choice(target, key, text, sandbox, choice)
      },
    )
  wake_loop.pass(during, fn(_, _, _) { Error(wake_loop.Gone) })
  assert sessions.read_session(context.turns, session)
    == Error(sessions.UnknownSession)
  assert pending(context, id) == []
}

pub fn a_full_pass_of_failed_looks_does_not_starve_the_next_wake_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let prefix = support.fresh("waiting")
  let ids =
    int.range(0, 201, [], list.prepend)
    |> list.map(fn(n) { prefix <> "-" <> int.to_string(n) })
  list.each(ids, fn(id) {
    let assert Ok(Nil) = trigger_wakes.add(db, id, id, id, id, 1, "")
    Nil
  })
  let assert Ok(first) = trigger_wakes.open(db)
  let assert Ok(last) = list.last(ids)
  assert !list.any(first, fn(wake) { wake.id == last })
  wake_loop.pass(context, fn(_, _, _) { Error(wake_loop.Unavailable) })
  let assert Ok(next) = trigger_wakes.open(db)
  let assert Ok(Nil) = trigger_erasure.of_sessions(db, ids)
  assert list.any(next, fn(wake) { wake.id == last })
}

pub fn a_missing_session_is_not_recreated_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let session = support.fresh("gone")
  let id = add(context, session)
  wake_loop.pass(context, fn(_, _, _) { Error(wake_loop.Gone) })
  assert pending(context, id) == []
  assert sessions.read_session(context.turns, session)
    == Error(sessions.UnknownSession)
}

pub fn an_unknown_permission_waits_but_a_disabled_person_starts_nothing_test() -> Nil {
  use context, session, id <- waiting
  let later = Context(..context, may_start: fn(_) { Ok(people.AskAgain) })
  wake_loop.pass(later, fn(_, _, _) { Error(wake_loop.Gone) })
  let assert [wake] = pending(context, id)
  assert wake.message == Some("(Woken: process 7 is gone.)")
  let disabled =
    Context(..context, may_start: fn(_) { Error(people.PersonDisabled) })
  wake_loop.pass(disabled, fn(_, _, _) { panic as "already fired" })
  assert pending(context, id) == []
  assert support.states(context, session) == [sessions.Failed("finished")]
}
