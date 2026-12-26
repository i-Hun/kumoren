//// Deletes the content of a conversation or of a person (ADR-0103). Each
//// conversation goes whole in one transaction, together with its entry in the
//// action log and the record that a restore reads. What is money or an action
//// log stays. A repeat is safe and finishes what was not done.

import approval_erasure
import audit
import delegation
import erasure.{type Tombstone}
import files
import gleam/bool
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/set
import gleam/string
import history
import hub/person_answers
import hub/record
import images
import instructions
import mattermost_erasure
import mcp_calls
import mcp_hub
import memory_erasure
import model_erasure
import people
import pog
import questions
import registry
import rights
import session_erasure
import sessions
import skill_erasure
import storage
import task_erasure
import trigger_erasure
import usage_requests
import webhook_erasure
import wiki_collection
import wiki_erasure

/// Conversations and records that one pass of retention takes. The next pass
/// takes more.
const pass_limit = 200

const memory_limit = 1000

/// Why not all is deleted. What is deleted stays deleted.
pub type Failure {
  NotStored(storage.Failure)
  /// Turns still run. They were asked to stop: ask again in a moment.
  Busy
  /// Nobody of this id has signed in.
  UnknownPerson
  /// A module could not say or do its part.
  Refused(detail: String)
}

/// For a terminal and a log.
pub fn failure_to_string(failure: Failure) -> String {
  case failure {
    NotStored(failure) -> string.inspect(failure)
    Busy ->
      "turns are still running and were asked to stop: run it again in a moment"
    UnknownPerson -> "no person has this id"
    Refused(detail:) -> detail
  }
}

/// One conversation, with the parts that its turns split off. `by` is who asked.
pub fn conversation(
  db: pog.Connection,
  turns: sessions.TurnStore,
  session_id: String,
  by by: audit.Actor,
) -> Result(Nil, Failure) {
  use parts <- result.try(stored(delegation.parts_of(db, [session_id])))
  let ids = [session_id, ..list.map(parts, fn(part) { part.1 })]
  use Nil <- result.try(stop(db, turns, ids))
  use tx <- storage.transaction(db, on_failure: NotStored)
  // Read again: under the lock no further part is made.
  use Nil <- result.try(stored(session_erasure.lock(tx, ids)))
  use parts <- result.try(stored(delegation.parts_of(tx, [session_id])))
  let ids = [session_id, ..list.map(parts, fn(part) { part.1 })]
  use unfinished <- result.try(stored(session_erasure.unfinished(tx, ids)))
  use <- bool.guard(unfinished != [], Error(Busy))
  use owner <- result.try(
    rights.session_owner(rights.in_transaction(tx), session_id:)
    |> person_answers.or_local
    |> result.map_error(refused),
  )
  use disks <- result.try(
    content(tx, ids, list.map(parts, fn(part) { part.0 }))
    |> stored,
  )
  use Nil <- result.try(
    stored(erasure.record(tx, erasure.Conversation(session_id), disks:)),
  )
  let target = record.session_target(owner, session_id)
  record.action(by, Some(owner), "conversation.erased", target, audit.Done)
  |> audit.record_action(tx, _)
  |> stored
}

/// What each module has of these conversations. Returns the sandboxes of their
/// turns that are still to be removed.
fn content(
  tx: pog.Connection,
  ids: List(String),
  part_tasks: List(String),
) -> Result(List(String), storage.Failure) {
  use erased <- result.try(session_erasure.erase(tx, ids))
  use collected <- result.try(wiki_collection.conversations(tx, ids))
  let turns = list.map(erased, fn(turn) { turn.turn_id })
  // The judge of a goal pays under a name made of the turn that it judges.
  let judged = list.map(turns, fn(turn) { "judge-" <> turn })
  use requests <- result.try(usage_requests.of_turns(
    tx,
    list.append(collected, list.append(turns, judged)),
  ))
  use Nil <- result.try(model_erasure.erase(tx, requests))
  use Nil <- result.try(history.erase(tx, turns))
  use Nil <- result.try(webhook_erasure.turns(tx, turns))
  use Nil <- result.try(approval_erasure.erase(tx, turns))
  use Nil <- result.try(questions.erase(tx, turns))
  use Nil <- result.try(mcp_calls.erase(tx, turns))
  use Nil <- result.try(images.erase(tx, turns))
  use Nil <- result.try(files.erase(tx, ids))
  use _ <- result.try(erase_memory(tx, memory_erasure.OfTurns(turns)))
  use Nil <- result.try(task_erasure.evidence(
    tx,
    session_ids: ids,
    turn_ids: turns,
  ))
  use Nil <- result.try(task_erasure.blank(tx, part_tasks))
  use Nil <- result.try(delegation.erase_titles(tx, ids))
  use Nil <- result.try(trigger_erasure.of_sessions(tx, ids))
  use Nil <- result.map(mattermost_erasure.of_sessions(tx, ids))
  list.filter_map(erased, fn(turn) { option.to_result(turn.sandbox, Nil) })
}

/// Asks every running turn of these conversations to stop. A turn that no
/// engine holds ends at once; the other ones end within seconds.
fn stop(
  db: pog.Connection,
  turns: sessions.TurnStore,
  ids: List(String),
) -> Result(Nil, Failure) {
  use unfinished <- result.map(stored(session_erasure.unfinished(db, ids)))
  use turn <- list.each(unfinished)
  case turn {
    session_erasure.Running(turn_id:, session_id:) -> {
      // Whatever it answers, the transaction looks again.
      let _ = sessions.stop_turn(turns, session_id:, turn_id:)
      Nil
    }
    session_erasure.OperationOpen(..) -> Nil
  }
}

/// Everything of a person who signed in. Disable them first, or they may begin
/// new work meanwhile. Returns how many conversations went.
pub fn person(
  db: pog.Connection,
  turns: sessions.TurnStore,
  person_id: String,
  by by: audit.Actor,
) -> Result(Int, Failure) {
  use everybody <- result.try(
    people.everybody(people.postgres(db))
    |> result.map_error(fn(refusal) { Refused(string.inspect(refusal)) }),
  )
  let known =
    person_id == people.local_user.id
    || list.any(everybody, fn(listed) { listed.person.id == person_id })
  use <- bool.guard(!known, Error(UnknownPerson))
  erase_person(db, turns, person_id, by)
}

fn erase_person(
  db: pog.Connection,
  turns: sessions.TurnStore,
  person_id: String,
  by: audit.Actor,
) -> Result(Int, Failure) {
  // Nothing new may start by itself while the conversations go.
  use Nil <- result.try(stored(trigger_erasure.of_person(db, person_id)))
  use there <- result.try(stored(conversations_of(db, person_id)))
  use erased <- result.try(each(db, turns, there, by))
  use Nil <- result.map(rest(db, person_id, by))
  erased
}

/// Their conversations that have a message or a file. The local user names
/// theirs without an entry in `rights`: they have all that are nobody else's.
fn conversations_of(
  db: pog.Connection,
  person_id: String,
) -> Result(List(String), storage.Failure) {
  use messaged <- result.try(session_erasure.all(db))
  use ages <- result.try(files.ages(db, older_than_days: 0))
  let there =
    set.from_list(list.append(
      messaged,
      list.map(ages, fn(age) { age.session_id }),
    ))
  case person_id == people.local_user.id {
    True -> {
      use owned <- result.map(rights.sessions_of_all(db))
      let others =
        owned
        |> list.filter(fn(row) { row.0 != person_id })
        |> list.map(fn(row) { row.1.0 })
        |> set.from_list
      set.to_list(set.difference(there, others))
    }
    False -> {
      use owned <- result.map(rights.sessions_of_person(db, person_id))
      list.map(owned, fn(one) { one.0 })
      |> list.filter(set.contains(there, _))
    }
  }
}

/// Every conversation that can go goes. A busy one is told at the end.
fn each(
  db: pog.Connection,
  turns: sessions.TurnStore,
  ids: List(String),
  by: audit.Actor,
) -> Result(Int, Failure) {
  use #(erased, busy) <- result.try(
    list.try_fold(ids, #(0, False), fn(done, id) {
      case conversation(db, turns, id, by:) {
        Ok(Nil) -> Ok(#(done.0 + 1, done.1))
        Error(Busy) -> Ok(#(done.0, True))
        Error(NotStored(_) as failure)
        | Error(Refused(_) as failure)
        | Error(UnknownPerson as failure) -> Error(failure)
      }
    }),
  )
  case busy {
    True -> Error(Busy)
    False -> Ok(erased)
  }
}

/// What a person has beside their conversations.
fn rest(
  db: pog.Connection,
  person_id: String,
  by: audit.Actor,
) -> Result(Nil, Failure) {
  use tx <- storage.transaction(db, on_failure: NotStored)
  use Nil <- result.try(stored(own_content(tx, person_id)))
  use Nil <- result.try(
    stored(
      erasure.record(tx, erasure.Person(person_id), disks: [
        // The disk of their own agent is named after them.
        person_id,
      ]),
    ),
  )
  let target = "person/" <> person_id
  record.action(by, None, "person.erased", target, audit.Done)
  |> audit.record_action(tx, _)
  |> stored
}

fn own_content(
  tx: pog.Connection,
  person_id: String,
) -> Result(Nil, storage.Failure) {
  use _ <- result.try(erase_memory(tx, memory_erasure.OfAuthor(person_id)))
  use Nil <- result.try(task_erasure.board(tx, "person/" <> person_id))
  use Nil <- result.try(instructions.erase(tx, person: person_id))
  use Nil <- result.try(webhook_erasure.of_person(tx, person_id))
  use Nil <- result.try(wiki_erasure.person(tx, person_id))
  let scope = "personal/" <> person_id
  use versions <- result.try(registry.erase_scope(tx, scope:))
  use proposed <- result.try(skill_erasure.scope(tx, scope:))
  use unused <- result.try(registry.unused_digests(
    tx,
    list.append(versions, proposed),
  ))
  use Nil <- result.try(skill_erasure.cards(tx, unused))
  use Nil <- result.try(mcp_hub.person_keys.forget(tx, person_id))
  mattermost_erasure.of_person(tx, person_id)
}

/// Deletes conversations in which nothing has happened for this many days.
/// Returns how many went.
pub fn quiet_conversations(
  db: pog.Connection,
  days days: Int,
) -> Result(Int, Failure) {
  use candidates <- result.try(stored(quiet(db, days)))
  let turns = sessions.postgres_turns(db)
  list.try_fold(candidates, 0, fn(count, id) {
    case conversation(db, turns, id, by: audit.Installation) {
      Ok(Nil) -> Ok(count + 1)
      // It woke up meanwhile.
      Error(Busy) -> Ok(count)
      Error(NotStored(_) as failure)
      | Error(Refused(_) as failure)
      | Error(UnknownPerson as failure) -> Error(failure)
    }
  })
}

/// A file is as much a sign of life as a message. One may also be all that a
/// conversation has.
fn quiet(
  db: pog.Connection,
  days: Int,
) -> Result(List(String), storage.Failure) {
  use messages <- result.try(session_erasure.quiet(
    db,
    older_than_days: days,
    limit: pass_limit,
  ))
  use ages <- result.try(files.ages(db, older_than_days: days))
  let #(old, fresh) = list.partition(ages, fn(age) { age.quiet })
  let fresh = set.from_list(list.map(fresh, fn(age) { age.session_id }))
  let old = list.map(old, fn(age) { age.session_id })
  use known <- result.map(session_erasure.known(db, old))
  let known = set.from_list(known)
  list.filter(messages, fn(id) { !set.contains(fresh, id) })
  |> list.append(list.filter(old, fn(id) { !set.contains(known, id) }))
}

/// Deletes memory records that nobody has changed for this many days.
pub fn old_memories(
  db: pog.Connection,
  days days: Int,
) -> Result(Int, Failure) {
  use tx <- storage.transaction(db, on_failure: NotStored)
  stored(erase_memory(tx, memory_erasure.Unchanged(days:, limit: memory_limit)))
}

fn erase_memory(
  tx: pog.Connection,
  which: memory_erasure.Which,
) -> Result(Int, storage.Failure) {
  use ids <- result.try(memory_erasure.erase(tx, which))
  use Nil <- result.map(memory_evidence(tx, ids))
  list.length(ids)
}

/// Retract the old revision, including pending work and paid replays.
pub fn memory_evidence(
  tx: pog.Connection,
  ids: List(String),
) -> Result(Nil, storage.Failure) {
  use keys <- result.try(wiki_collection.memories(tx, ids))
  use <- bool.guard(keys == [], Ok(Nil))
  use requests <- result.try(usage_requests.of_turns(tx, keys))
  model_erasure.erase(tx, requests)
}

/// For a restored database, before any hub runs: does again what was erased
/// after its backup was taken. Returns how many erasures that were.
pub fn again(
  db: pog.Connection,
  tombstones: List(Tombstone),
) -> Result(Int, Failure) {
  let turns = sessions.postgres_turns(db)
  list.try_fold(tombstones, 0, fn(count, tombstone) {
    use applied <- result.try(stored(erasure.is_applied(db, tombstone)))
    use <- bool.guard(applied, Ok(count))
    case tombstone.subject {
      erasure.Conversation(session_id) ->
        conversation(db, turns, session_id, by: audit.Installation)
      // They may have signed up after the backup, and then there is nothing.
      erasure.Person(id) ->
        erase_person(db, turns, id, audit.Installation) |> result.replace(Nil)
    }
    |> result.replace(count + 1)
  })
}

fn stored(outcome: Result(value, storage.Failure)) -> Result(value, Failure) {
  result.map_error(outcome, NotStored)
}

fn refused(refusal: rights.Refusal) -> Failure {
  case refusal {
    rights.TryAgain -> NotStored(storage.Unavailable)
    rights.Invalid(_)
    | rights.NotFound
    | rights.Denied
    | rights.TeamExists
    | rights.RoleChanged
    | rights.LastAdministrator
    | rights.AdministratorExists
    | rights.Failed(_) -> Refused(string.inspect(refusal))
  }
}
