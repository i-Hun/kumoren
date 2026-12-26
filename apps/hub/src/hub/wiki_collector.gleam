//// A supervised pass takes at most one personal memory revision and one
//// pending input. Nothing holds a database connection over the paid call.

import gleam/erlang/process.{type Subject}
import gleam/list
import gleam/option.{None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import hub/context.{type Context, Context}
import hub/erase
import hub/guard
import hub/wiki_extract
import hub/wiki_model
import memory
import memory_erasure
import model_erasure
import people
import pog
import storage
import wiki
import wiki_collection.{type Job} as collection
import wisp

const every_ms = 5000

pub fn supervised(context: Context) -> supervision.ChildSpecification(Nil) {
  supervision.worker(fn() {
    actor.new_with_initialiser(1000, fn(tick: Subject(Nil)) {
      process.send_after(tick, every_ms, Nil)
      actor.initialised(tick) |> Ok
    })
    |> actor.on_message(fn(tick, _) {
      guard.run("personal wiki collection interrupted", fn() {
        case pass(context) {
          Ok(_) -> Nil
          Error(_) -> wisp.log_warning("personal wiki collection unavailable")
        }
      })
      process.send_after(tick, every_ms, Nil)
      actor.continue(tick)
    })
    |> actor.start
  })
}

/// The cursor moves even over an unsafe record, but never past a failed write.
fn scan(db: pog.Connection) -> Result(Nil, storage.Failure) {
  use tx <- storage.transaction(db, on_failure: fn(failure) { failure })
  use chosen <- result.try(collection.scan(tx))
  case chosen {
    None -> Ok(Nil)
    Some(cursor) -> {
      use found <- result.try(memory.next_personal(
        tx,
        cursor.person,
        cursor.revision,
        cursor.record_id,
      ))
      case found {
        None -> collection.advance(tx, cursor, None)
        Some(#(revision, id, text)) -> {
          // A later revision invalidates even a pending or in-flight reading
          // of the original. Do this also when the new text fails screening.
          use Nil <- result.try(erase.memory_evidence(tx, [id]))
          let screened = case wiki_extract.safe(text) {
            True -> Some(text)
            False -> None
          }
          collection.advance(
            tx,
            collection.Cursor(cursor.person, revision, id),
            screened,
          )
        }
      }
    }
  }
}

/// Returns the number of changes committed, not the number proposed.
pub fn pass(context: Context) -> Result(Int, storage.Failure) {
  use Nil <- result.try(scan(context.db))
  use found <- result.try(collection.claim(context.db))
  case found {
    None -> Ok(0)
    Some(job) -> collect(context, job)
  }
}

fn collect(context: Context, job: Job) -> Result(Int, storage.Failure) {
  let db = context.db
  let active = fn() {
    {
      job.person == people.local_user.id
      || people.is_active(context.people, job.person) == Ok(True)
    }
    && collection.active(db, job) == Ok(True)
    && current(db, job) == Ok(True)
  }
  let answers =
    model_erasure.while_present(db, context.answers, fn(tx) {
      use live <- result.try(current(tx, job))
      case live {
        False -> Ok(False)
        True -> collection.present(tx, job)
      }
    })
  let reader = Context(..context, answers:)
  case wiki_model.ask(reader, job.person, job.key, job.text, active) {
    Ok(#(facts, tokens)) -> finish(db, job, tokens, facts)
    // Retry a live source with the original paid request key.
    Error(wiki_model.Unavailable) -> {
      use live <- result.try(current(db, job))
      case live {
        True -> Error(storage.Unavailable)
        False -> finish(db, job, 0, [])
      }
    }
    Error(wiki_model.Refused(_)) -> {
      wisp.log_warning("personal wiki model request refused")
      finish(db, job, 0, [])
    }
  }
}

fn current(db: pog.Connection, job: Job) -> Result(Bool, storage.Failure) {
  case job.record_id {
    "" -> Ok(True)
    id -> memory_erasure.current(db, job.person, id, job.revision)
  }
}

fn finish(
  db: pog.Connection,
  job: Job,
  tokens: Int,
  facts: List(wiki_extract.Fact),
) -> Result(Int, storage.Failure) {
  let commit = collection.finish(_, job, tokens, save(_, job, facts))
  case job.record_id {
    "" -> commit(db)
    id -> {
      // Same lock order as correction: switch, revision, evidence. If a
      // rescan has already replaced this job, never retract its successor.
      use tx <- storage.transaction(db, on_failure: fn(failure) { failure })
      use Nil <- result.try(collection.lock_memory(tx, job.person))
      use live <- result.try(current(tx, job))
      case live {
        True -> commit(tx)
        False -> {
          use present <- result.try(collection.present(tx, job))
          case present {
            False -> Ok(0)
            True -> erase.memory_evidence(tx, [id]) |> result.replace(0)
          }
        }
      }
    }
  }
}

fn save(
  tx: pog.Connection,
  job: Job,
  facts: List(wiki_extract.Fact),
) -> Result(Int, storage.Failure) {
  let scope = "personal/" <> job.person
  use count, fact <- list.try_fold(facts, 0)
  let subject = wiki.Subject(scope, fact.kind, "", fact.title)
  case wiki.collect(tx, subject, fact.text, job.source, fact.topic) {
    Ok(True) -> Ok(count + 1)
    Ok(False) -> Ok(count)
    Error(wiki.Failed(failure)) -> Error(failure)
    Error(wiki.Invalid(_))
    | Error(wiki.NotFound)
    | Error(wiki.Overtaken)
    | Error(wiki.Exists(_))
    | Error(wiki.Deleted) ->
      Error(storage.Defect("invalid personal wiki evidence"))
  }
}
