//// One yes for a list of calls. The person sees every call of the list that
//// needs a yes, and a yes for the list becomes a yes for each of them. From
//// there on each is a call like any other: checked again, sent at most once and
//// recorded. Which calls need a yes is written down when the list first comes.

import approvals
import gleam/bool
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/gateway
import hub/held_call.{type Call, type Failure, Call}
import hub/mcp/free_call
import hub/named_approvers
import hub/reply
import hub/send_record
import hub/send_reply
import mcp_calls
import mcp_hub
import mcp_plans
import sessions
import storage
import wisp.{type Response}

/// Finds the tools with these names, or answers without `next`.
pub type Known =
  fn(List(String), fn(List(#(String, mcp_hub.Tool))) -> Response) -> Response

type Row {
  Row(
    /// Its place in the list, from 1: lines that are blank do not count.
    number: Int,
    line: mcp_plans.Line,
  )
}

/// A person can look through so many calls at the most.
const list_limit = 1000

const changed_text =
  "not done: the file has changed since this list first came, and some of its calls may have been made. Check what happened before you make a new list"

/// The id of a call of the list, as the engine makes it.
fn row_id(call: Call, number: Int) -> String {
  call.id <> "/" <> int.to_string(number)
}

/// Asks the person once about all calls of a list that need a yes, or about a
/// whole plan (ADR-0070).
pub fn run(context: Context, call: Call, known: Known) -> Response {
  let no = fn(why) { send_reply.done("not done: " <> why) }
  case mcp_plans.read_lines(call.arguments) {
    Error(why) -> no(mcp_plans.unreadable_line_to_string(why))
    Ok([]) -> no("the file has no calls")
    Ok(lines) -> {
      use <- bool.lazy_guard(list.length(lines) > list_limit, fn() {
        no("a file may have up to 1000 calls")
      })
      use <- bool.lazy_guard(
        !held_call.valid_id(row_id(call, list_limit)),
        fn() { reply.problem("invalid_body", 422) },
      )
      let rows =
        list.index_map(lines, fn(line, index) { Row(number: index + 1, line:) })
      // What a list asks for is settled once: the catalog may change while the
      // person decides, or after some of the calls were made.
      use <- settled(context, call, rows)
      let references = list.map(lines, fn(line) { line.tool }) |> list.unique
      use tools <- known(references)
      let asks = fn(reference) {
        list.any(tools, fn(tool) {
          tool.0 == reference && mcp_hub.asks({ tool.1 }.mode)
        })
      }
      let plan = mcp_plans.is_plan(lines)
      let alone =
        list.find(tools, fn(tool) { { tool.1 }.mode == mcp_hub.ask_alone })
      let minutes = context.approval_seconds / 60
      case alone, mcp_plans.check_plan(lines, asks:, minutes:) {
        Ok(#(reference, _)), _ if plan || references != [reference] ->
          no(
            reference
            <> " cannot be taken back, so a person decides about it alone. Put its calls into a file of their own, without \"with\" and \"expect\"",
          )
        _, Error(why) -> no(mcp_plans.plan_problem_to_string(why))
        _, Ok(Nil) -> {
          let asking = list.filter(rows, fn(row) { asks(row.line.tool) })
          use <- one_people(context, asking)
          settle(context, call, rows, asking)
        }
      }
    }
  }
}

/// One question has one set of people who may answer it (ADR-0113).
fn one_people(
  context: Context,
  asking: List(Row),
  next: fn() -> Response,
) -> Response {
  case named_approvers.rules(context) {
    Error(refusal) -> held_call.failed(held_call.Stored(refusal))
    Ok(rules) -> {
      let tools = list.map(asking, fn(row) { row.line.tool }) |> list.unique
      case named_approvers.apart(rules, tools) {
        None -> next()
        Some(tool) ->
          send_reply.done(
            "not done: other people allow "
            <> tool
            <> " than the rest of the file. Put its calls into a file of their own",
          )
      }
    }
  }
}

fn is_plan(rows: List(Row)) -> Bool {
  list.map(rows, fn(row) { row.line }) |> mcp_plans.is_plan
}

/// Goes on with a list that came before, whatever its tools ask now.
fn settled(
  context: Context,
  call: Call,
  rows: List(Row),
  otherwise: fn() -> Response,
) -> Response {
  let earlier =
    mcp_calls.find_call(
      context.db,
      turn_id: call.grant.turn_id,
      call_id: call.id,
      tool: call.tool,
      arguments: call.arguments,
    )
  case earlier {
    Ok(mcp_calls.New) -> otherwise()
    Ok(mcp_calls.Finished(result:)) -> {
      let numbers = string.split(result, ",")
      list.filter(rows, fn(row) {
        list.contains(numbers, int.to_string(row.number))
      })
      |> allow(context, call, rows, _)
    }
    Ok(mcp_calls.Reused) ->
      held_call.refuse(context, call, "reused_call_id", changed_text)
    Ok(mcp_calls.Unfinished) | Ok(mcp_calls.TooMany) ->
      reply.defect("a list without its questions")
    Error(refusal) -> free_call.refused(refusal)
  }
}

/// Writes down which calls of a new list the person is asked about, and asks.
fn settle(
  context: Context,
  call: Call,
  rows: List(Row),
  asking: List(Row),
) -> Response {
  let Call(grant:, id: call_id, tool:, arguments:) = call
  let turn_id = grant.turn_id
  use <- all_seen(context, call, shown(rows, asking))
  let kept = {
    use tx <- storage.transaction(context.db, free_call.unstored)
    use earlier <- result.try(mcp_calls.start_call(
      tx,
      turn_id:,
      call_id:,
      tool:,
      arguments:,
      session_id: grant.session_id,
      address: None,
      limit: None,
    ))
    // The same list was sent twice to us, and the other one was faster.
    use <- bool.guard(earlier != mcp_calls.New, Ok(Nil))
    use _ <- result.try(case is_plan(rows) {
      True ->
        list.map(rows, fn(row) { row.line })
        |> mcp_plans.keep_plan(tx, turn_id:, list_id: call_id, lines: _)
      False -> Ok(Nil)
    })
    list.map(asking, fn(row) { int.to_string(row.number) })
    |> string.join(",")
    |> mcp_calls.finish_call(tx, turn_id:, call_id:, result: _)
  }
  case kept {
    Error(refusal) -> free_call.refused(refusal)
    Ok(Nil) -> {
      use <- settled(context, call, rows)
      reply.defect("a list without a record")
    }
  }
}

fn all_seen(
  context: Context,
  call: Call,
  rows: List(Row),
  next: fn() -> Response,
) -> Response {
  case
    list.find(rows, fn(row) { gateway.hides(mcp_plans.show_line(row.line)) })
  {
    Error(Nil) -> next()
    Ok(row) ->
      held_call.refuse(
        context,
        call,
        "hidden_characters",
        "not done: call "
          <> int.to_string(row.number)
          <> " holds invisible or direction-changing characters, and the person could not see what they allow",
      )
  }
}

/// The calls that the person reads: all of a plan, or those that need a yes.
fn shown(rows: List(Row), asking: List(Row)) -> List(Row) {
  case is_plan(rows) && asking != [] {
    True -> rows
    False -> asking
  }
}

/// What the yes is for, letter by letter.
fn text(rows: List(Row), asking: List(Row)) -> String {
  let plan = is_plan(rows)
  let head = case plan, list.length(rows) - list.length(asking) {
    True, _ ->
      "A plan of "
      <> count(rows)
      <> ", one after another. It ends when one of them fails."
    False, 0 -> count(rows) <> "."
    False, others ->
      count(asking)
      <> ". The file has "
      <> int.to_string(others)
      <> " more that no person has to allow."
  }
  let line = fn(row: Row) {
    let note = case list.contains(asking, row) {
      True -> ""
      False -> "\n   * needs no yes"
    }
    int.to_string(row.number) <> ". " <> mcp_plans.show_line(row.line) <> note
  }
  [head, ..list.map(shown(rows, asking), line)] |> string.join("\n")
}

fn count(rows: List(Row)) -> String {
  case list.length(rows) {
    1 -> "1 call"
    calls -> int.to_string(calls) <> " calls"
  }
}

/// Asks about the calls that need a yes, and answers `ready` when there is
/// nothing more to ask. The same list again gives the same answer.
fn allow(
  context: Context,
  call: Call,
  rows: List(Row),
  asking: List(Row),
) -> Response {
  let plan = is_plan(rows)
  let ready = fn() { send_reply.ready(plan) }
  use <- bool.lazy_guard(asking == [], ready)
  let text = text(rows, asking)
  let call = Call(..call, arguments: text)
  let id = send_record.request_id(call.grant.turn_id, call.id)
  case approvals.find_question(context.db, id) {
    Error(refusal) -> held_call.failed(held_call.Stored(refusal))
    Ok(found) -> {
      let state = case found {
        Some(question)
          if question.tool == call.tool && question.arguments == text
        -> Some(question.state)
        _ -> None
      }
      // The calls of a plan get their yes one by one, when they go.
      let calls = case plan {
        True -> []
        False -> asking
      }
      let open = fn() { given(context, call, id, calls, ready) }
      use <- bool.lazy_guard(state == Some(approvals.Used), ready)
      use <- bool.lazy_guard(state == Some(approvals.Approved), open)
      use _ <- held_call.run(context, call, view: held_call.view(text))
      open()
    }
  }
}

fn given(
  context: Context,
  call: Call,
  request_id: String,
  rows: List(Row),
  ready: fn() -> Response,
) -> Response {
  let outcome = give(context, call, request_id, rows)
  // The same list was sent twice to us, and the other one was faster.
  let used = Error(held_call.Stored(approvals.AlreadyUsed))
  use <- bool.lazy_guard(outcome == used, ready)
  case outcome {
    Ok(Nil) -> ready()
    Error(failure) -> held_call.not_begun(context, call, failure)
  }
}

/// The yes for the list becomes one for each call. Stop cannot pass between the
/// lock of the claim and that.
fn give(
  context: Context,
  call: Call,
  request_id: String,
  rows: List(Row),
) -> Result(Nil, Failure) {
  let turn_id = call.grant.turn_id
  use tx <- storage.transaction(context.db, fn(failure) {
    held_call.Stored(send_record.unavailable(failure))
  })
  use _ <- result.try(
    sessions.lock_claim(
      tx,
      call.grant.session_id,
      turn_id,
      call.grant.claim_number,
    )
    |> result.map_error(held_call.Claim),
  )
  let calls =
    list.map(rows, fn(row) {
      let id = send_record.request_id(turn_id, row_id(call, row.number))
      #(id, row.line.tool, row.line.arguments)
    })
  approvals.use_for_list(
    tx,
    request_id,
    turn_id,
    call.tool,
    call.arguments,
    calls,
  )
  |> result.map_error(held_call.Stored)
}
