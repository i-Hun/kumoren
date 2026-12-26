//// Work that no request of a person asks for. Every copy of the hub asks for
//// the run of each period, and the number of the period is the key of the job:
//// one job exists for all copies. A job may run again after a crash, so every
//// task is safe to repeat.

import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import gleam/string
import gleam/time/timestamp
import hub/erase
import hub/guard
import hub/kept_objects
import hub/retention_setting.{type Retention}
import hub/spent_images
import jobs
import objects.{type Bucket}
import pog
import storage
import triggers
import usage
import webhooks
import wisp

const hour = 3600

const day = 86_400

/// A reservation is sent at once. One that waits a day has lost its hub.
const unsent_after = day

/// An object that no record names. A repeat of a slow upload has ended by then,
/// and a backup has read the objects that its database names.
const stray_after = day

/// How long the key and the error of a finished job are kept.
const keep_jobs = 2_592_000

/// How long the history of a trigger keeps a run.
const keep_runs = 2_592_000

/// How long a program can read what it was told.
const keep_notices = 2_592_000

/// Attempts.
const usual = 3

/// How often a copy asks. Shorter than every period.
const every_ms = 60_000

/// Why a task did not do all of its work.
pub type TaskFailure {
  RequestsNotListed(storage.Failure)
  NotReleased(usage.Refusal)
  JobsNotDropped(jobs.Failure)
  ImagesNotRemoved(spent_images.Failure)
  StraysNotDeleted(objects.Failure)
  ObjectsNotCopied(kept_objects.Failure)
  NoticesNotDropped(storage.Failure)
  RunsNotDropped(storage.Failure)
  NotExpired(erase.Failure)
}

/// For the log and the record of the job.
pub fn task_failure_to_string(failure: TaskFailure) -> String {
  case failure {
    RequestsNotListed(failure) -> string.inspect(failure)
    NotReleased(refusal) -> string.inspect(refusal)
    JobsNotDropped(failure) -> string.inspect(failure)
    ImagesNotRemoved(failure) -> spent_images.failure_to_string(failure)
    StraysNotDeleted(failure) -> string.inspect(failure)
    ObjectsNotCopied(failure) -> kept_objects.failure_to_string(failure)
    NoticesNotDropped(failure) -> string.inspect(failure)
    RunsNotDropped(failure) -> string.inspect(failure)
    NotExpired(failure) -> erase.failure_to_string(failure)
  }
}

/// Work that comes back every period.
pub type Task {
  Task(
    /// The queue of its jobs.
    name: String,
    period_seconds: Int,
    /// Of one period. The next period tries again anyway.
    attempts: Int,
    /// Returns how many records it changed.
    run: fn(pog.Connection, Bucket) -> Result(Int, TaskFailure),
  )
}

/// The list of the installation, with the reasons in `docs/adr/0066-scheduled-maintenance.md`.
pub fn tasks(retention: Retention) -> List(Task) {
  [
    Task("maintenance_unsent_holds", hour, usual, fn(db, _) {
      release_unsent(db, older_than_seconds: unsent_after)
    }),
    Task("maintenance_finished_jobs", day, usual, fn(db, _) {
      jobs.drop_finished(db, older_than_seconds: keep_jobs)
      |> result.map_error(JobsNotDropped)
    }),
    Task("maintenance_spent_images", hour, usual, fn(db, _) {
      spent_images.remove(db) |> result.map_error(ImagesNotRemoved)
    }),
    Task("maintenance_stray_objects", hour, usual, fn(db, bucket) {
      objects.sweep(db, bucket, older_than_seconds: stray_after)
      |> result.map_error(StraysNotDeleted)
    }),
    // After a change of the bucket one attempt may be too short for all. The next
    // one goes on where it was stopped.
    Task("maintenance_copy_objects", hour, 10, fn(db, bucket) {
      kept_objects.copy(db, bucket) |> result.map_error(ObjectsNotCopied)
    }),
    Task("maintenance_old_notices", day, usual, fn(db, _) {
      webhooks.drop_old(db, older_than_seconds: keep_notices)
      |> result.map_error(NoticesNotDropped)
    }),
    Task("maintenance_old_runs", day, usual, fn(db, _) {
      triggers.drop_old(db, keep_runs)
      |> result.map_error(RunsNotDropped)
    }),
    // It takes a part of what is due, and the next period goes on.
    Task("maintenance_retention", hour, usual, fn(db, _) {
      expire(db, retention) |> result.map_error(NotExpired)
    }),
  ]
}

/// Deletes what is older than the installation keeps it (ADR-0103).
fn expire(
  db: pog.Connection,
  retention: Retention,
) -> Result(Int, erase.Failure) {
  use conversations <- result.try(case retention.conversation_days {
    Some(days) -> erase.quiet_conversations(db, days:)
    None -> Ok(0)
  })
  use memories <- result.map(case retention.memory_days {
    Some(days) -> erase.old_memories(db, days:)
    None -> Ok(0)
  })
  conversations + memories
}

/// Returns the money of the requests that will not be sent.
pub fn release_unsent(
  db: pog.Connection,
  older_than_seconds older_than_seconds: Int,
) -> Result(Int, TaskFailure) {
  use requests <- result.try(
    usage.unsent(db, older_than_seconds)
    |> result.map_error(RequestsNotListed),
  )
  let store = usage.postgres(db)
  // One bad record must not keep the money of the ones after it.
  let #(released, failed) = {
    use #(released, failed), request_id <- list.fold(requests, #(0, None))
    case release(store, request_id) {
      Ok(count) -> #(released + count, failed)
      Error(failure) -> #(released, option.or(failed, Some(failure)))
    }
  }
  case failed {
    None -> Ok(released)
    Some(failure) -> Error(failure)
  }
}

/// How many holds this call returned.
fn release(store: usage.Store, request_id: String) -> Result(Int, TaskFailure) {
  case usage.release(store, request_id:) {
    Ok(usage.Done) -> Ok(1)
    // Another pass or a late sender was first.
    Ok(usage.Repeated)
    | Error(usage.AlreadySent)
    | Error(usage.AlreadySettled)
    | Error(usage.AlreadyReleased) -> Ok(0)
    Error(usage.Invalid(_) as refusal)
    | Error(usage.LimitReached(_) as refusal)
    | Error(usage.Failed(_) as refusal)
    | Error(usage.UnknownBudget as refusal)
    | Error(usage.BudgetExhausted as refusal)
    | Error(usage.TurnLimitReached as refusal)
    | Error(usage.TurnRequestsExhausted as refusal)
    | Error(usage.RequestIdReused as refusal)
    | Error(usage.UnknownRequest as refusal)
    | Error(usage.NotSent as refusal)
    | Error(usage.SettledDifferently as refusal)
    | Error(usage.TryAgain as refusal) -> Error(NotReleased(refusal))
  }
}

/// Asks for the run of the period that holds this moment.
pub fn ask(
  db: pog.Connection,
  task: Task,
  at unix_seconds: Int,
) -> Result(jobs.Receipt, jobs.EnqueueRefusal) {
  jobs.enqueue(
    db,
    queue: task.name,
    key: int.to_string(unix_seconds / task.period_seconds),
    payload: "",
    attempts: task.attempts,
  )
}

/// Runs the jobs of one task. A failure is stored with the job and logged.
pub fn worker(task: Task, db: pog.Connection, bucket: Bucket) -> jobs.Worker {
  use _ <- jobs.worker(queue: task.name, lease_seconds: 300, idle_ms: 5000)
  case task.run(db, bucket) {
    Ok(_) -> jobs.done
    Error(failure) -> {
      let reason = task_failure_to_string(failure)
      wisp.log_error(task.name <> " failed: " <> reason)
      jobs.retry(reason)
    }
  }
}

/// The process that asks, at its start and then once a period of `period_ms`.
pub fn supervised(
  db: pog.Connection,
  tasks: List(Task),
) -> supervision.ChildSpecification(Nil) {
  supervision.worker(fn() { start(db, tasks, period_ms: every_ms) })
}

/// The same with another period, for tests.
pub fn start(
  db: pog.Connection,
  tasks: List(Task),
  period_ms period_ms: Int,
) -> actor.StartResult(Nil) {
  actor.new_with_initialiser(1000, fn(tick: Subject(Nil)) {
    process.send(tick, Nil)
    actor.initialised(tick) |> Ok
  })
  |> actor.on_message(fn(tick, _) {
    guard.run("maintenance not asked for", fn() { ask_all(db, tasks) })
    process.send_after(tick, period_ms, Nil)
    actor.continue(tick)
  })
  |> actor.start
}

fn ask_all(db: pog.Connection, tasks: List(Task)) -> Nil {
  let #(now, _) =
    timestamp.system_time() |> timestamp.to_unix_seconds_and_nanoseconds
  use task <- list.each(tasks)
  case ask(db, task, at: now) {
    Ok(_) -> Nil
    Error(refusal) ->
      wisp.log_warning(
        task.name <> " not asked for: " <> string.inspect(refusal),
      )
  }
}

/// One line for each task: its last run and the newest error.
pub fn report(
  db: pog.Connection,
  tasks: List(Task),
) -> Result(String, jobs.Failure) {
  use lines <- result.map(
    list.try_map(tasks, fn(task) {
      use last <- result.map(jobs.last_run(db, queue: task.name))
      task.name
      <> case last {
        None -> ": not run"
        Some(run) ->
          ": "
          <> run.state
          <> ", attempt "
          <> int.to_string(run.attempt)
          <> " at "
          <> run.attempted_at
          <> case run.last_error {
            None -> ""
            Some(error) -> ", last error: " <> error
          }
      }
    }),
  )
  string.join(lines, "\n")
}
