//// The tasks of the file, on the boards of the teams. No card gets a plan, so
//// nothing starts by itself or at a time.

import audit
import gleam/bool
import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/autonomy.{type Autonomy}
import hub/platform_import/file
import hub/platform_import/part.{
  type Part, type People, type Reason, type Stopped, Part, Reason, Stopped,
}
import hub/platform_import/report.{LeftOut, Moved, Present}
import hub/task_evidence as evidence
import pog
import task_assignments
import tasks

/// The characters that a result of a task may have.
const result_limit = 100_000

/// Who does the tasks: the name that stands for the agent, and how much it does
/// without asking.
pub type Agent {
  Agent(name: String, autonomy: Autonomy)
}

/// A task of the file that is here now.
type Card {
  Card(
    board: String,
    id: String,
    /// Made by this import.
    new: Bool,
    /// Done once this import ends.
    done: Bool,
    record: file.Task,
  )
}

/// A card, what became of its record and what to note about it.
type Added {
  Added(card: Card, fate: report.Fate, notes: List(String))
}

/// One record of the file with the card that it gave, if any.
type Made {
  Made(id: String, card: Option(Card), part: Part)
}

/// The cards by the ids of the file.
type Cards =
  Dict(String, Option(Card))

/// What a card waits for.
type Parent {
  Parent(id: String, done: Bool)
}

pub fn run(
  tx: pog.Connection,
  file: file.File,
  known: People,
  agent: Agent,
) -> Result(Part, Stopped) {
  let store = tasks.postgres_recorded(tx, actor: audit.Installation)
  use made <- result.try(
    list.try_map(part.once(file.tasks, fn(task) { task.id }), fn(record) {
      let #(task, repeated) = record
      let entry = part.entry(report.Tasks, task.id, _)
      let out = fn(reason) {
        Made(task.id, None, Part([entry(LeftOut(reason))], []))
      }
      case repeated {
        True -> Ok(out(part.twice))
        False -> {
          use added <- result.map(add(tx, store, file, task, known, agent))
          case added {
            Ok(Added(card:, fate:, notes:)) ->
              Made(task.id, Some(card), Part([entry(fate)], notes))
            Error(Reason(reason)) -> out(reason)
          }
        }
      }
    }),
  )
  // The first of two records with one id decides.
  let cards =
    list.fold(list.reverse(made), dict.new(), fn(cards, made) {
      dict.insert(cards, made.id, made.card)
    })
  use links <- result.try(links(store, file, cards))
  let new =
    list.flat_map(made, fn(made) { option.values([made.card]) })
    |> list.filter(fn(card) { card.new })
  use _ <- result.try(list.try_each(new, cancel(store, _)))
  use _ <- result.map(finish(store, list.filter(new, fn(card) { card.done })))
  part.join(list.append(list.map(made, fn(made) { made.part }), [links]))
}

fn add(
  tx: pog.Connection,
  store: tasks.Store,
  file: file.File,
  task: file.Task,
  known: People,
  agent: Agent,
) -> Result(Result(Added, Reason), Stopped) {
  let board = "team/" <> task.team
  let id = "import-" <> part.key(file.source, ["task", task.id])
  use exists <- result.try(part.scope_exists(tx, board))
  use <- bool.guard(!exists, Ok(Error(part.no_team(task.team))))
  case tasks.get(store, board_id: board, task_id: id) {
    Ok(here) -> {
      let done = here.status == tasks.Done
      let closed = case task.status {
        file.Open -> True
        file.Done -> done
        file.Cancelled -> here.status == tasks.Cancelled
      }
      let notes = case closed {
        True -> []
        False -> [
          "task "
          <> part.quoted(task.id)
          <> " is not closed here: an import changes no task that is here",
        ]
      }
      Ok(Ok(Added(Card(board, id, False, done, task), Present, notes)))
    }
    Error(refusal) ->
      case refusal == tasks.UnknownTask {
        True -> create(store, task, board, id, known, agent)
        False -> task_reason(refusal) |> result.map(Error)
      }
  }
}

fn create(
  store: tasks.Store,
  task: file.Task,
  board: String,
  id: String,
  known: People,
  agent: Agent,
) -> Result(Result(Added, Reason), Stopped) {
  // The result is written last, when a refusal could not leave the task out.
  let unkept =
    option.map(task.result, fn(text) {
      string.length(text) > result_limit || string.contains(text, "\u{0000}")
    })
  use <- bool.guard(
    unkept == Some(True),
    Ok(Error(Reason("its result is too long or holds the null character"))),
  )
  let #(assignee, notes) = assignee(task, known, agent)
  let acceptance = case
    task.status == file.Open
    && assignee == Some(agent.name)
    && autonomy.needs_acceptance(agent.autonomy)
  {
    True -> task_assignments.needs_review
    False -> task_assignments.no_review
  }
  // An imported completion has no human review here.
  use <- bool.guard(
    evidence.check_review(task.body, acceptance) != Ok(Nil)
      || evidence.check_criteria(task.body, False) != Ok(Nil),
    Ok(
      Error(Reason(
        "evidence requires an open agent task with human review and criteria",
      )),
    ),
  )
  let created =
    tasks.create(
      store,
      board_id: board,
      task_id: id,
      title: task.title,
      body: task.body,
      acceptance:,
      parents: [],
      assignee:,
    )
  case created {
    Ok(_) -> {
      let card = Card(board, id, True, task.status == file.Done, task)
      Ok(Ok(Added(card, Moved, notes)))
    }
    Error(refusal) -> task_reason(refusal) |> result.map(Error)
  }
}

/// Who the task is for here, with a note when it is not who the file says. An
/// assignee gets no role: without one in the team they do not see the board.
fn assignee(
  task: file.Task,
  known: People,
  agent: Agent,
) -> #(Option(String), List(String)) {
  case task.assignee {
    None -> #(None, [])
    Some("agent") -> #(Some(agent.name), [])
    Some(id) ->
      case part.person(known, id) {
        Ok(person) -> #(Some(person.id), [])
        Error(Reason(reason)) -> #(None, [
          "task " <> part.quoted(task.id) <> " has no assignee: " <> reason,
        ])
      }
  }
}

/// Why a refusal leaves a record out. A database that did not answer stops all.
fn task_reason(refusal: tasks.Refusal) -> Result(Reason, Stopped) {
  case refusal {
    tasks.Invalid(field:) -> Ok(Reason("its " <> field <> " is not allowed"))
    tasks.UnknownTask -> Ok(Reason("one of the two is not on this board"))
    tasks.IdReused ->
      Ok(Reason("an import put it on the board of another team"))
    tasks.NotAllowed -> Ok(Reason("the task has started or ended"))
    tasks.Cycle -> Ok(Reason("the task would wait for itself"))
    tasks.StaleClaim
    | tasks.ClaimKeyReused
    | tasks.TryAgain
    | tasks.Failed(_) -> Error(broken(refusal))
  }
}

fn broken(refusal: tasks.Refusal) -> Stopped {
  Stopped("tasks: " <> string.inspect(refusal))
}

fn links(
  store: tasks.Store,
  file: file.File,
  cards: Cards,
) -> Result(Part, Stopped) {
  let all =
    list.flat_map(file.tasks, fn(task) {
      list.map(task.waits_for, fn(parent) { #(task.id, parent) })
    })
  use entries <- result.map(
    list.try_map(all, fn(wanted) {
      let #(child, parent) = wanted
      use fate <- result.map(link(store, file.source, cards, child, parent))
      report.Entry(
        report.TaskLinks,
        part.quoted(child) <> " waits for " <> part.quoted(parent),
        fate,
      )
    }),
  )
  Part(entries, [])
}

fn link(
  store: tasks.Store,
  source: String,
  cards: Cards,
  child: String,
  parent: String,
) -> Result(report.Fate, Stopped) {
  case dict.get(cards, child) {
    Ok(Some(card)) -> {
      use waited <- result.try(waited_for(store, source, cards, card, parent))
      case waited {
        Error(Reason(reason)) -> Ok(LeftOut(reason))
        Ok(parent) -> write_link(store, card, parent)
      }
    }
    Ok(None) | Error(Nil) -> Ok(LeftOut("its task was left out"))
  }
}

fn write_link(
  store: tasks.Store,
  card: Card,
  parent: Parent,
) -> Result(report.Fate, Stopped) {
  // A done task cannot wait: it could never be claimed and finished.
  use <- bool.guard(
    card.new && card.done && !parent.done,
    Ok(LeftOut("its task is done and the one it waits for is not")),
  )
  case
    tasks.link(
      store,
      board_id: card.board,
      parent_id: parent.id,
      child_id: card.id,
    )
  {
    Ok(tasks.Applied) -> Ok(Moved)
    Ok(tasks.Repeated) -> Ok(Present)
    Error(refusal) ->
      task_reason(refusal)
      |> result.map(fn(reason) { LeftOut(reason.text) })
  }
}

/// The task that a card waits for, and whether it is done once the import ends.
/// An earlier file of the same source may have moved it.
fn waited_for(
  store: tasks.Store,
  source: String,
  cards: Cards,
  card: Card,
  parent: String,
) -> Result(Result(Parent, Reason), Stopped) {
  case dict.get(cards, parent) {
    Ok(Some(found)) -> Ok(Ok(Parent(found.id, found.done)))
    Ok(None) -> Ok(Error(Reason("the task that it waits for was left out")))
    Error(Nil) -> {
      let id = "import-" <> part.key(source, ["task", parent])
      case tasks.get(store, board_id: card.board, task_id: id) {
        Ok(found) -> Ok(Ok(Parent(id, found.status == tasks.Done)))
        Error(refusal) -> task_reason(refusal) |> result.map(Error)
      }
    }
  }
}

fn cancel(store: tasks.Store, card: Card) -> Result(Nil, Stopped) {
  case card.record.status {
    file.Cancelled ->
      tasks.cancel(store, board_id: card.board, task_id: card.id)
      |> result.replace(Nil)
      |> result.map_error(broken)
    file.Open | file.Done -> Ok(Nil)
  }
}

/// Claims and finishes the done tasks, each after those it waits for.
fn finish(store: tasks.Store, cards: List(Card)) -> Result(Nil, Stopped) {
  use waiting <- result.try(
    list.try_fold(cards, [], fn(waiting, card) {
      use task <- result.try(
        tasks.get(store, board_id: card.board, task_id: card.id)
        |> result.map_error(broken),
      )
      case task.status == tasks.Ready {
        False -> Ok([card, ..waiting])
        True -> complete(store, card, task) |> result.replace(waiting)
      }
    }),
  )
  case waiting, list.length(waiting) < list.length(cards) {
    [], _ -> Ok(Nil)
    [_, ..], True -> finish(store, list.reverse(waiting))
    [card, ..], False ->
      Error(Stopped("task " <> part.quoted(card.record.id) <> " cannot be done"))
  }
}

fn complete(
  store: tasks.Store,
  card: Card,
  task: tasks.Task,
) -> Result(Nil, Stopped) {
  // A person's own task is theirs, any other attempt is the import's.
  let worker = case card.record.assignee, task.assignee {
    Some("agent"), _ | _, None -> "person/import"
    _, Some(assignee) -> "person/" <> assignee
  }
  use lease <- result.try(
    tasks.claim(
      store,
      board_id: card.board,
      task_id: card.id,
      worker_id: worker,
      claim_key: card.id,
      ttl_seconds: 60,
      assignee: task.assignee,
    )
    |> result.map_error(broken),
  )
  tasks.finish(
    store,
    board_id: card.board,
    task_id: card.id,
    claim_no: lease.claim_no,
    result: card.record.result,
  )
  |> result.replace(Nil)
  |> result.map_error(broken)
}
