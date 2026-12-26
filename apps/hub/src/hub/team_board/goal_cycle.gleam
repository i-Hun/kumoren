//// One step of a goal: wait for the turn of the current cycle, check its
//// result, then finish the card, block it or send the next cycle.
////
//// No progress, written down in advance (ADR-0076): a command gives the same
//// exit code and output in 3 cycles in a row; without a command the result of
//// the executor is the same as that of the cycle before.

import gleam/bool
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/access
import hub/team_board/cycles
import hub/team_board/goal_verdict.{type Run, Run} as verdict
import hub/team_board/settle
import hub/team_board/shared.{type Problem}
import sessions
import task_goals.{type Cycle, type Goal, type Judged}
import tasks

/// The same output of a command in so many cycles is no progress.
const same_outputs = 3

const result_limit = 100_000

/// Advance the current cycle using the messages and verdicts already stored.
pub fn step(run: Run) -> Result(Nil, Problem) {
  use entries <- result.try(shared.entries(run.board.context, run.session_id))
  case list.reverse(run.cycles) {
    [] -> adopt(run, entries)
    [current, ..before] ->
      case current.message_sequence, current.key.cycle_no, before {
        None, 1, _ -> adopt(run, entries)
        None, number, [previous, ..] ->
          case previous.judged {
            Some(judged) -> send(run, number, judged, None)
            None -> Ok(Nil)
          }
        None, _, [] -> Ok(Nil)
        Some(_), _, _ -> follow(run, entries, current, before)
      }
  }
}

/// The first cycle is the turn that the start of the card opened.
fn adopt(run: Run, entries: List(sessions.Entry)) -> Result(Nil, Problem) {
  case shared.opening(entries) {
    Some(first) if first.correction == Some(sessions.Cancelled) -> cancelled(run)
    Some(first) -> {
      let goals = shared.goals(run.board.context)
      let key = task_goals.Key(run.task.task_id, run.origin, 1)
      use _ <- result.try(
        task_goals.open_cycle(goals, key, run.session_id) |> shared.refusable,
      )
      task_goals.sent(goals, key, first.sequence, replaces: None)
      |> shared.refusable
    }
    None -> overdue(run, None)
  }
}

fn follow(
  run: Run,
  entries: List(sessions.Entry),
  current: Cycle,
  before: List(Cycle),
) -> Result(Nil, Problem) {
  case shared.cycle_turn(entries, current) {
    None -> unanswered(run, entries, current, before)
    Some(turn) ->
      case turn.state {
        sessions.Running | sessions.Waiting -> overdue(run, Some(turn))
        // `settle` blocks a failed turn and releases a stopped one.
        sessions.Stopping | sessions.Stopped | sessions.Failed(..) -> Ok(Nil)
        sessions.Done(answer:, ..) ->
          case current.judged {
            Some(judged) -> act(run, current, before, judged, answer)
            None -> check(run, current, before, turn.turn_id, answer)
          }
      }
  }
}

fn cancelled(run: Run) -> Result(Nil, Problem) {
  block(run, tasks.NeedsInput, "goal: the cycle message was cancelled")
}

/// A correction that a turn of the starter took in needs another send when the
/// conversation falls quiet. A cancelled message must not be sent again.
fn unanswered(
  run: Run,
  entries: List(sessions.Entry),
  current: Cycle,
  before: List(Cycle),
) -> Result(Nil, Problem) {
  let found =
    list.find(entries, fn(entry) {
      Some(entry.sequence) == current.message_sequence
    })
  case found {
    Error(Nil) -> overdue(run, None)
    Ok(mine) if mine.correction == Some(sessions.Cancelled) -> cancelled(run)
    Ok(mine) if mine.waiting -> overdue(run, None)
    Ok(mine) -> {
      let again =
        list.filter(entries, fn(entry) {
          entry.sequence > mine.sequence && entry.text == mine.text
        })
        |> list.last
      case again, before {
        // Sent again by a hub that did not live to write it down.
        Ok(later), _ if later.correction == Some(sessions.Cancelled) ->
          cancelled(run)
        Ok(later), _ ->
          task_goals.sent(
            shared.goals(run.board.context),
            current.key,
            later.sequence,
            replaces: Some(mine.sequence),
          )
          |> shared.refusable
        Error(Nil), [previous, ..] ->
          case talking(entries), previous.judged {
            False, Some(judged) ->
              send(run, current.key.cycle_no, judged, Some(mine.sequence))
            True, _ | False, None -> overdue(run, None)
          }
        Error(Nil), [] -> overdue(run, None)
      }
    }
  }
}

/// Whether a turn of the conversation works: the starter may be talking there.
fn talking(entries: List(sessions.Entry)) -> Bool {
  list.any(entries, fn(entry) {
    case entry.turn {
      Some(turn) -> shared.is_active(turn.state)
      None -> False
    }
  })
}

/// A turn that works past the deadline or the budget is stopped. It is stopped
/// first: after the death of a hub in between, `settle` blocks the card, but
/// nothing would stop the turn of a blocked one.
fn overdue(run: Run, turn: Option(sessions.Turn)) -> Result(Nil, Problem) {
  use reason <- result.try(limit_reached(run))
  case reason {
    None -> Ok(Nil)
    Some(reason) -> {
      use _ <- result.try(case turn {
        Some(turn) -> shared.stop_turn(run.board.context, run.session_id, turn)
        None -> Ok(Nil)
      })
      block(run, tasks.NeedsInput, reason)
    }
  }
}

fn check(
  run: Run,
  current: Cycle,
  before: List(Cycle),
  turn_id: String,
  answer: String,
) -> Result(Nil, Problem) {
  let goals = shared.goals(run.board.context)
  use judged <- result.try(case run.goal.check {
    task_goals.Command(_) -> {
      use found <- result.map(
        task_goals.command_result(goals, turn_id) |> shared.refusable,
      )
      Some(verdict.by_command(turn_id, found))
    }
    task_goals.Judge -> {
      let digest = shared.digest([answer])
      let previous = list.first(before) |> option.from_result
      case option.then(previous, fn(cycle) { cycle.judged }) {
        // The same result again: it is not judged twice.
        Some(last) if last.evidence_digest == digest ->
          Ok(Some(task_goals.Judged(..last, turn_id:, judge_cost_micro: 0)))
        Some(_) | None -> verdict.by_judge(run, turn_id, answer, digest)
      }
    }
  })
  case judged {
    // Nothing is known yet: the next pass asks again.
    None -> overdue(run, None)
    Some(judged) -> {
      use _ <- result.try(
        task_goals.judge(goals, current.key, judged) |> shared.refusable,
      )
      // The first verdict of a cycle stays, also that of another hub.
      use stored <- result.try(
        task_goals.cycles(goals, run.task.task_id) |> shared.refusable,
      )
      let stored =
        list.filter(stored, fn(cycle) { cycle.key.claim_no == run.origin })
      case list.reverse(stored) {
        [latest, ..before] ->
          case latest.key == current.key, latest.judged {
            True, Some(judged) ->
              act(Run(..run, cycles: stored), latest, before, judged, answer)
            _, _ -> Ok(Nil)
          }
        [] -> Ok(Nil)
      }
    }
  }
}

fn act(
  run: Run,
  current: Cycle,
  before: List(Cycle),
  judged: Judged,
  answer: String,
) -> Result(Nil, Problem) {
  case judged.verdict {
    task_goals.Passed -> finish(run, answer)
    task_goals.Unreadable ->
      block(run, tasks.Transient, "goal: unreadable judge: " <> judged.gaps)
    task_goals.JudgeFailed ->
      block(run, tasks.Transient, "goal: the judge failed: " <> judged.gaps)
    task_goals.CheckMissing ->
      block(run, tasks.Transient, "goal: " <> judged.gaps)
    task_goals.Failed -> {
      let number = current.key.cycle_no
      let limit = number >= run.goal.max_cycles
      use <- bool.lazy_guard(limit, fn() {
        let note =
          "goal: the limit of "
          <> int.to_string(run.goal.max_cycles)
          <> " cycles is reached: "
          <> judged.gaps
        block(run, tasks.NeedsInput, note)
      })
      use <- bool.lazy_guard(no_progress(run.goal, before, judged), fn() {
        block(run, tasks.NeedsInput, "goal: no progress: " <> judged.gaps)
      })
      send(run, number + 1, judged, None)
    }
  }
}

fn no_progress(goal: Goal, before: List(Cycle), judged: Judged) -> Bool {
  let same = fn(cycle: Cycle) {
    option.map(cycle.judged, fn(last) { last.evidence_digest })
    == Some(judged.evidence_digest)
  }
  let needed = case goal.check {
    task_goals.Command(_) -> same_outputs - 1
    task_goals.Judge -> 1
  }
  let last = list.take(before, needed)
  list.length(last) == needed && list.all(last, same)
}

fn finish(run: Run, answer: String) -> Result(Nil, Problem) {
  let answer = settle.clip(answer, result_limit)
  end(run, fn(claim_no) {
    tasks.finish(
      run.board.store,
      board_id: shared.id(run.board),
      task_id: run.task.task_id,
      claim_no:,
      result: Some(answer),
    )
  })
}

fn block(
  run: Run,
  reason: tasks.BlockReason,
  note: String,
) -> Result(Nil, Problem) {
  end(run, fn(claim_no) {
    tasks.block(
      run.board.store,
      board_id: shared.id(run.board),
      task_id: run.task.task_id,
      claim_no:,
      reason:,
      note: settle.clip(note, 2000),
    )
  })
}

fn end(
  run: Run,
  change: fn(Int) -> Result(tasks.Outcome, tasks.Refusal),
) -> Result(Nil, Problem) {
  settle.end_attempt(run.board, run.task, run.attempt, change)
  |> result.replace(Nil)
}

fn limit_reached(run: Run) -> Result(Option(String), Problem) {
  cycles.limit_reached(run.board.context, run.goal, run.cycles)
}

/// The message of a cycle goes into the conversation of the attempt. Its request
/// key comes from the attempt, the cycle and the message that it replaces, so a
/// repeat sends nothing again. The limits are looked at first: a hub that cannot
/// send must not wait past them.
fn send(
  run: Run,
  number: Int,
  judged: Judged,
  replaces: Option(Int),
) -> Result(Nil, Problem) {
  let context = run.board.context
  let goals = shared.goals(context)
  let key = task_goals.Key(run.task.task_id, run.origin, number)
  use reason <- result.try(limit_reached(run))
  use <- bool.lazy_guard(reason != None, fn() {
    block(run, tasks.NeedsInput, option.unwrap(reason, ""))
  })
  case access.may_start_work(context, run.session_id) {
    Error(access.Unknown) -> Ok(Nil)
    Error(access.NotActive) ->
      block(
        run,
        tasks.NeedsInput,
        "goal: the member who started it may not work here any more",
      )
    Error(access.KeyEnded) ->
      block(run, tasks.NeedsInput, "goal: the key of its program has ended")
    Ok(_) -> {
      let text = verdict.message(run.goal, number, judged)
      // Read now: the starter may have written while the judge was asked.
      use entries <- result.try(shared.entries(context, run.session_id))
      // Our own message of this cycle, sent before a crash, has an active turn.
      let ours =
        replaces == None
        && list.any(entries, fn(entry) {
          entry.correction != Some(sessions.Cancelled) && entry.text == text
        })
      use <- bool.guard(talking(entries) && !ours, Ok(Nil))
      use _ <- result.try(
        task_goals.open_cycle(goals, key, run.session_id) |> shared.refusable,
      )
      let request = run.name <> "-" <> int.to_string(number)
      use receipt <- result.try(
        context.accept_message(
          run.session_id,
          case replaces {
            None -> request
            Some(sequence) -> request <> "-" <> int.to_string(sequence)
          },
          text,
          sessions.per_turn_sandbox,
        )
        |> result.map_error(shared.Turn),
      )
      use _ <- result.try(
        task_goals.sent(goals, key, receipt.sequence, replaces:)
        |> shared.refusable,
      )
      // A Stop or a cancel may have won: then no cycle starts.
      use now <- result.try(shared.get(run.board, run.task.task_id))
      use <- bool.guard(
        now.claim_no == run.attempt.claim_no && now.status == tasks.Running,
        Ok(Nil),
      )
      shared.stop(run.board, run.person, run.origin, run.task.task_id)
    }
  }
}
