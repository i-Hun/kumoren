//// Starts what is due (ADR-0094): each due trigger and each event of a program
//// becomes a run, and each run a
//// message of the person who made the trigger. Whether they may is asked again
//// every time. Every step is safe to repeat and to run in several hubs: the
//// message of a run has one request key. It is not on the HTTP path, because a
//// check of a person can ask their provider.

import audit
import gleam/bit_array
import gleam/bool
import gleam/crypto
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import gleam/string
import gleam/time/timestamp
import history
import hub/access
import hub/access_record
import hub/context.{type Context}
import hub/guard
import hub/memory_consent
import hub/record
import hub/run_delivery
import people
import rights
import sessions
import storage
import triggers.{type Waiting}
import wisp

const every_ms = 2000

/// The characters that a message may have.
const message_limit = 32_000

/// How long a run waits for a sign-in service or a database that gives no
/// answer. The same as for other work without a browser (ADR-0022).
pub const gives_up_after_seconds = 21_600

/// What becomes of a run that was not sent now.
pub type Stays {
  /// Looked at again, until it is too late.
  Later
  Never(code: String)
  /// And nothing of this trigger starts until its person resumes it.
  Paused(code: String)
}

pub fn supervised(context: Context) -> supervision.ChildSpecification(Nil) {
  supervision.worker(fn() { start(context, period_ms: every_ms) })
}

pub fn start(
  context: Context,
  period_ms period_ms: Int,
) -> actor.StartResult(Nil) {
  actor.new_with_initialiser(1000, fn(tick: Subject(Nil)) {
    process.send_after(tick, period_ms, Nil)
    actor.initialised(tick) |> Ok
  })
  |> actor.on_message(fn(tick, _) {
    guard.run("triggers not run", fn() {
      let #(now, _) =
        timestamp.system_time()
        |> timestamp.to_unix_seconds_and_nanoseconds
      pass(context, now:)
    })
    process.send_after(tick, period_ms, Nil)
    actor.continue(tick)
  })
  |> actor.start
}

/// Adds the runs that are due at `now`, then sends those that wait.
pub fn pass(context: Context, now now: Int) -> Nil {
  let due = triggers.fire(context.db, now:)
  report("triggers not fired", due)
  let waiting = triggers.waiting(context.db)
  report("runs not read", waiting)
  list.each(result.unwrap(waiting, []), run(context, _))
}

fn report(failed: String, outcome: Result(a, storage.Failure)) -> Nil {
  case outcome {
    Ok(_) -> Nil
    Error(failure) ->
      wisp.log_warning(failed <> ": " <> string.inspect(failure))
  }
}

fn run(context: Context, waiting: Waiting) -> Nil {
  case send(context, waiting) {
    Ok(#(name, delivery)) ->
      end(context, waiting, triggers.Sent(name), delivery, audit.Allowed)
    Error(Later) ->
      case waiting.late_seconds > gives_up_after_seconds {
        True -> refuse(context, waiting, "no_answer")
        False -> Nil
      }
    Error(Never(code)) -> refuse(context, waiting, code)
    Error(Paused(code)) -> {
      refuse(context, waiting, code)
      report(
        "trigger not paused",
        triggers.pause(
          context.db,
          person_id: waiting.person_id,
          id: waiting.trigger_id,
        ),
      )
    }
  }
}

fn refuse(context: Context, waiting: Waiting, code: String) -> Nil {
  end(context, waiting, triggers.Refused(code), None, audit.Denied)
}

fn end(
  context: Context,
  waiting: Waiting,
  outcome: triggers.Outcome,
  delivery: Option(triggers.Delivery),
  decision: audit.Outcome,
) -> Nil {
  record.keep(
    context,
    record.action(
      audit.Engine,
      Some(waiting.person_id),
      "trigger.run",
      "trigger/" <> waiting.trigger_id,
      decision,
    ),
  )
  report("run not ended", triggers.end(context.db, waiting, outcome, delivery))
}

/// Sends the message of the run and returns the name of its conversation, and
/// what became of its way to the chat so far.
fn send(
  context: Context,
  waiting: Waiting,
) -> Result(#(String, Option(triggers.Delivery)), Stays) {
  use Nil <- result.try(may_start(context, waiting.person_id))
  use Nil <- result.try(may_use(context, waiting.person_id, waiting.team))
  let name = case waiting.conversation {
    Some(name) -> name
    // The same for every repeat of this run.
    None ->
      "trigger-"
      <> string.slice(waiting.trigger_id, 0, 16)
      <> "-"
      <> int.to_string(waiting.slot)
  }
  use sandbox_name <- result.try(case waiting.team {
    None -> Ok(waiting.person_id)
    Some(_) ->
      case access.sandbox(context) {
        Some(_) -> Ok(sessions.per_turn_sandbox)
        None -> Error(Never("no_sandbox"))
      }
  })
  use session_id <- result.try(conversation(context, waiting, name))
  let message = message(waiting)
  use Nil <- result.try(case waiting.script {
    None -> Ok(Nil)
    Some(_) ->
      triggers.bind(
        context.db,
        waiting.trigger_id,
        waiting.slot,
        session_id,
        message,
      )
      |> result.replace_error(Later)
  })
  let key = triggers.message_key(waiting.trigger_id, waiting.slot)
  use receipt <- result.try(
    context.accept_message(session_id, key, message, sandbox_name)
    |> result.map_error(not_accepted),
  )
  use Nil <- result.try(case receipt {
    sessions.Accepted(_) -> Ok(Nil)
    sessions.Replayed(sequence) -> {
      // The person may have cancelled the message after the first sender died.
      use entries <- result.try(
        sessions.read_session(context.turns, session_id:)
        |> result.replace_error(Later),
      )
      case list.find(entries, fn(entry) { entry.sequence == sequence }) {
        Ok(entry) if entry.correction == Some(sessions.Cancelled) ->
          Error(Never("message_cancelled"))
        Ok(_) -> Ok(Nil)
        Error(Nil) -> Error(Never("conversation_gone"))
      }
    }
  })
  run_delivery.start(context, waiting, session_id, receipt.sequence)
  |> result.map(fn(delivery) { #(name, delivery) })
  |> result.replace_error(Later)
}

fn not_accepted(refusal: sessions.Refusal) -> Stays {
  case refusal == sessions.TryAgain {
    True -> Later
    False -> {
      wisp.log_warning(
        "run of a trigger not accepted: " <> string.inspect(refusal),
      )
      Never("not_accepted")
    }
  }
}

/// The prompt first, so that the conversation is called after it. The same for
/// every repeat of a run.
fn message(waiting: Waiting) -> String {
  // A message that a working turn takes in is not run first, so the agent has
  // to see the script too.
  let script = case waiting.script {
    None -> ""
    Some(script) ->
      memory_consent.script_opening
      <> "It runs before you, and you are called only when it does not end with "
      <> "0:\n"
      <> script
  }
  case waiting.event {
    None ->
      waiting.prompt
      <> "\n\n(Started by the trigger \""
      <> waiting.name
      <> "\", planned for "
      <> waiting.planned_wall
      <> " "
      <> waiting.zone
      <> ".)"
      <> script
      <> silence(waiting)
    Some(event) -> {
      let head =
        waiting.prompt
        <> script
        <> silence(waiting)
        <> "\n\n(Started by the trigger \""
        <> waiting.name
        <> "\" on an event of another program."
      with_data(head, event)
    }
  }
}

fn silence(waiting: Waiting) -> String {
  case waiting.report == triggers.chat_if_news {
    True -> run_delivery.ask_for_silence
    False -> ""
  }
}

/// Both a trigger event and a background command can bring outside data.
pub fn with_data(opening: String, data: String) -> String {
  let head = opening <> " " <> history.outside_data_opening <> "\n\n"
  case
    string.code_unit_size(head) + string.code_unit_size(data) <= message_limit
  {
    True -> head <> data
    False -> head <> clip(data, message_limit - string.length(head))
  }
}

/// Code points are never fewer than the characters that a message counts.
fn clip(text: String, limit: Int) -> String {
  text
  |> string.to_utf_codepoints
  |> list.take(limit)
  |> string.from_utf_codepoints
}

pub fn may_start(context: Context, person_id: String) -> Result(Nil, Stays) {
  case context.may_start(person_id) {
    Ok(people.MayStart) -> Ok(Nil)
    Ok(people.AskAgain) | Ok(people.NoAnswer(..)) -> Error(Later)
    Error(people.TryAgain(..)) -> Error(Later)
    Error(people.PersonDisabled) -> Error(Paused("person_disabled"))
    Error(people.NotSignedIn) -> Error(Never("not_allowed_while_away"))
    Error(people.AttemptRefused)
    | Error(people.ProviderRefused(..))
    | Error(people.AwaitingApproval)
    | Error(people.UnknownPerson)
    | Error(people.LocalUser)
    | Error(people.Failed(..)) -> Error(Never("person_not_allowed"))
  }
}

fn may_use(
  context: Context,
  person_id: String,
  team: Option(String),
) -> Result(Nil, Stays) {
  use team <- given(team)
  context.conversations.may_use(person_id, "team/" <> team)
  |> result.map_error(stays(_, "not_in_team"))
}

fn given(
  team: Option(String),
  next: fn(String) -> Result(Nil, Stays),
) -> Result(Nil, Stays) {
  case team {
    Some(team) -> next(team)
    None -> Ok(Nil)
  }
}

/// A conversation that was named has to be there: none is begun in its place.
fn conversation(
  context: Context,
  waiting: Waiting,
  name: String,
) -> Result(String, Stays) {
  let person = waiting.person_id
  let new = waiting.conversation == None
  use <- bool.lazy_guard(new, fn() {
    case waiting.team {
      None -> access.conversation(context, person, name)
      Some(team) -> {
        let id =
          crypto.strong_random_bytes(16)
          |> bit_array.base16_encode
          |> string.lowercase
        context.conversations.open_team(person, team, name, id)
      }
    }
    |> recorded(context, person, _)
  })
  heard_in(context, person, waiting.team, name)
  |> recorded(context, person, _)
}

/// The session of a conversation of the person that has a message already. For
/// the local user every name would find a session, so the messages are asked
/// for.
pub fn heard_in(
  context: Context,
  person_id: String,
  team: Option(String),
  name: String,
) -> Result(String, rights.Refusal) {
  use session_id <- result.try(case team {
    None -> access.existing_conversation(context, person_id, name)
    Some(team) -> context.conversations.find_team(person_id, team, name)
  })
  case sessions.read_session(context.turns, session_id:) {
    Ok([_, ..]) -> Ok(session_id)
    Ok([]) -> Error(rights.NotFound)
    Error(refusal) ->
      case refusal == sessions.UnknownSession {
        True -> Error(rights.NotFound)
        False -> Error(rights.TryAgain)
      }
  }
}

fn recorded(
  context: Context,
  person: String,
  found: Result(String, rights.Refusal),
) -> Result(String, Stays) {
  case access_record.conversation(context, person, found), found {
    Ok(Nil), Ok(session_id) -> Ok(session_id)
    Error(_), Ok(_) -> Error(Later)
    _, Error(refusal) -> Error(stays(refusal, "conversation_gone"))
  }
}

fn stays(refusal: rights.Refusal, code: String) -> Stays {
  case refusal {
    rights.TryAgain -> Later
    rights.NotFound
    | rights.Denied
    | rights.Invalid(..)
    | rights.TeamExists
    | rights.RoleChanged
    | rights.LastAdministrator
    | rights.AdministratorExists
    | rights.Failed(..) -> Never(code)
  }
}
