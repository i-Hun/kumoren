//// A warm request extends a paid input. Only quotations from the planned
//// slice can enter the checkpoint: the rest of the request stays verbatim.

import agent_loop
import gleam/bit_array
import gleam/bool
import gleam/dict
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import history
import hub/context.{type Context}
import hub/context_plan
import hub/split_guard
import hub/status_line
import identity
import models
import usage

pub type Request {
  Request(input: String, prefix: Int)
}

pub type Invalid {
  InvalidTools
  InvalidReply
}

/// The claim number changes on recovery, not the permissions. Each send and
/// publication checks the current claim separately.
pub fn route(ctx: Context, grant: identity.Grant) -> models.Route {
  case models.cacheable(ctx.route) {
    False -> ctx.route
    True -> {
      let rights = #(
        grant.session_id,
        grant.turn_id,
        grant.model,
        grant.agent,
        grant.written_agent,
        grant.tools,
        ctx.autonomy,
        ctx.model_profile,
      )
      models.scoped(ctx.route, string.inspect(rights), 0)
    }
  }
}

fn message(row: history.Message) -> agent_loop.Message {
  case row {
    history.System(text) -> agent_loop.system_message(text)
    history.User(text) -> agent_loop.user_message(text)
    history.ModelReply(text, reasoning, calls) ->
      agent_loop.assistant_message(
        text,
        reasoning,
        list.map(calls, fn(call) {
          agent_loop.tool_call(call.id, call.name, call.arguments)
        }),
      )
    history.ToolResult(id, content, image) ->
      agent_loop.tool_result_message(id, content, image)
  }
}

fn encode(rows: List(agent_loop.Message), tools: String) -> String {
  "{\"messages\":"
  <> agent_loop.messages_json(rows)
  <> ",\"tools\":"
  <> tools
  <> "}"
}

pub fn cold(
  source: List(history.Message),
  tokens: Int,
  tools: String,
) -> String {
  encode(
    list.append(list.map(source, message), [
      agent_loop.summary_instruction(tokens),
    ]),
    tools,
  )
}

/// The engine's canonical JSON ends in the tool array. The entire input is
/// checked against the planner before the suffix can be used.
pub fn tools(input: String) -> Result(String, Invalid) {
  use #(_, suffix) <- result.try(
    string.split_once(input, "],\"tools\":")
    |> result.replace_error(InvalidTools),
  )
  case string.ends_with(suffix, "]}") {
    True -> {
      // A duplicate top-level messages field must not replace the slice.
      let array = string.drop_end(suffix, 1)
      use _ <- result.map(
        json.parse(array, decode.list(decode.dynamic))
        |> result.replace_error(InvalidTools),
      )
      array
    }
    False -> Error(InvalidTools)
  }
}

fn instruction(start: Int, count: Int, tokens: Int) -> agent_loop.Message {
  agent_loop.user_message(
    "Handoff. Use ONLY messages "
    <> int.to_string(start)
    <> " through "
    <> int.to_string(start + count - 1)
    <> " (1-based, system first). "
    <> "Later rows stay verbatim. Return JSON {\"facts\":[...],\"instructions\":[...]} "
    <> "with short exact quotes of facts, decisions and open steps, and user instructions. "
    <> "Quote every restriction of the user word for word. "
    <> "No reasoning, tool arguments or invented outcomes. At most "
    <> int.to_string(tokens)
    <> " tokens. Call no tool.",
  )
}

pub fn build(
  ctx: Context,
  grant: identity.Grant,
  allowance: split_guard.Allowance,
  events: List(history.Recorded),
  source: List(history.Message),
  tools: String,
  tokens: Int,
) -> Result(Option(Request), history.Refusal) {
  let tokens = int.min(tokens, models.max_output_tokens(ctx.route))
  use <- bool.guard(!models.cacheable(ctx.route) || tokens < 32, Ok(None))
  let replies =
    list.filter_map(events, fn(row) {
      case row.event {
        history.Said(history.ModelReply(..) as reply) ->
          Ok(#(row.sequence, reply))
        history.Said(history.System(_))
        | history.Said(history.User(_))
        | history.Said(history.ToolResult(..))
        | history.Compacted(_)
        | history.CallStarted(_)
        | history.CallHeld(_) -> Error(Nil)
      }
    })
  let number = list.length(replies)
  let id = grant.turn_id <> "/model-" <> int.to_string(number)
  use attempts <- result.try(
    usage.attempts(ctx.db, allowance.turn_id, id)
    |> result.map_error(context_plan.refusal),
  )
  case list.last(attempts), list.last(replies) {
    Ok(attempt), Ok(#(seq, reply)) if attempt.cost_micro != None -> {
      let answers = models.postgres(ctx.db)
      use saved <- result.try(
        answers.find(attempt.request_id)
        |> result.replace_error(history.TryAgain),
      )
      case saved {
        Some(saved) if saved.model == grant.model -> {
          use <- bool.guard(!matches(saved.output, reply), Ok(None))
          let before = list.take_while(events, fn(row) { row.sequence < seq })
          use snapshots <- result.try(
            context_plan.snapshots(
              ctx,
              grant.turn_id,
              number,
              string.code_unit_size(tools),
              before,
              events,
            )
            |> result.map_error(context_plan.refusal),
          )
          case snapshots {
            Some(context_plan.Snapshots(previous, used, limit, full)) -> {
              use prefix <- result.try(
                status_line.previous(
                  ctx,
                  allowance,
                  id,
                  number,
                  previous,
                  used,
                  limit,
                )
                |> result.map_error(context_plan.refusal),
              )
              let prior = list.map(prefix, message)
              use <- bool.guard(
                models.request_digest(route(ctx, grant), encode(prior, tools))
                  != saved.input_digest,
                Ok(None),
              )
              let start = position(previous, source, 0)
              Ok(extend(
                ctx,
                previous,
                prior,
                full,
                source,
                tools,
                tokens,
                start,
                saved.input_tokens,
              ))
            }
            None -> Ok(None)
          }
        }
        _ -> Ok(None)
      }
    }
    _, _ -> Ok(None)
  }
}

fn matches(output: String, reply: history.Message) -> Bool {
  let call = {
    use id <- decode.field("id", decode.string)
    use name <- decode.field("name", decode.string)
    use arguments <- decode.field("arguments", decode.string)
    decode.success(history.ToolCall(id, name, arguments))
  }
  let decoder = {
    use text <- decode.field("content", decode.string)
    use reasoning <- decode.optional_field("reasoning", "", decode.string)
    use calls <- decode.field("tool_calls", decode.list(call))
    decode.success(history.ModelReply(text, reasoning, calls))
  }
  json.parse(output, decoder) == Ok(reply)
}

/// Where `source` begins among the messages of the request.
fn position(
  messages: List(history.Message),
  source: List(history.Message),
  before: Int,
) -> Int {
  case messages {
    [_, ..rest] ->
      case list.take(messages, list.length(source)) == source {
        True -> before
        False -> position(rest, source, before + 1)
      }
    [] -> before
  }
}

fn extend(
  ctx: Context,
  previous: List(history.Message),
  prior: List(agent_loop.Message),
  full: List(history.Message),
  source: List(history.Message),
  tools: String,
  tokens: Int,
  start: Int,
  sent_tokens: Int,
) -> Option(Request) {
  let count = list.length(previous)
  let #(kept, added) = list.split(full, count)
  // An edit, moved image or earlier checkpoint can invalidate the prefix.
  use <- bool.guard(kept != previous || list.any(full, has_image), None)
  let length = list.length(source)
  use <- bool.guard(
    list.take(list.drop(previous, start), length) != source,
    None,
  )
  let ask = instruction(start + 1, length, tokens)
  let rows = list.append(prior, list.append(list.map(added, message), [ask]))
  let input = encode(rows, tools)
  // Output is already reserved outside input_tokens. The provider counted the
  // request before; what follows it counts one token per byte, with room for
  // the chat template and marks, without assuming a cache hit.
  let unsent = bytes(input) - bytes(encode(prior, tools))
  case
    sent_tokens + unsent + 1024 + 16 * { list.length(rows) - count }
    <= ctx.input_tokens
  {
    True -> Some(Request(input, list.length(prior)))
    False -> None
  }
}

fn has_image(row: history.Message) -> Bool {
  case row {
    history.ToolResult(image: Some(_), ..) -> True
    history.System(_)
    | history.User(_)
    | history.ModelReply(..)
    | history.ToolResult(image: None, ..) -> False
  }
}

pub fn content(output: String) -> Result(String, Invalid) {
  let decoder = {
    use text <- decode.field("content", decode.string)
    use calls <- decode.field("tool_calls", decode.list(decode.dynamic))
    use cut <- decode.optional_field("cut", False, decode.bool)
    decode.success(#(text, calls, cut))
  }
  case json.parse(output, decoder) {
    Ok(#(text, [], False)) ->
      case
        string.trim(text) != ""
        && !string.contains(text, "\u{0000}")
        && !string.contains(text, "Journal confirmed file changes:")
        && !string.contains(text, "Tool outcomes:")
      {
        True -> Ok(text)
        False -> Error(InvalidReply)
      }
    _ -> Error(InvalidReply)
  }
}

/// The working copy presents earlier summaries as user messages. An instruction
/// must occur both in the selected copy and in a person's original words.
pub fn validate(
  output: String,
  source: List(history.Message),
  user_words: List(String),
  bytes: Int,
) -> Result(String, Invalid) {
  use text <- result.try(content(output))
  let decoder = {
    use facts <- decode.field("facts", decode.list(decode.string))
    use instructions <- decode.field("instructions", decode.list(decode.string))
    use fields <- decode.then(decode.dict(decode.string, decode.dynamic))
    decode.success(#(facts, instructions, dict.size(fields)))
  }
  use #(facts, instructions, fields) <- result.try(
    json.parse(text, decoder) |> result.replace_error(InvalidReply),
  )
  // Once anyone has spoken mid-turn, those words are in the source, as a row or
  // inside an earlier summary that may have quoted only part of them.
  let has_instruction =
    user_words != []
    && list.any(source, fn(row) {
      case row {
        history.User(_) -> True
        history.System(_) | history.ModelReply(..) | history.ToolResult(..) ->
          False
      }
    })
  use <- bool.guard(
    fields != 2
      || facts == []
      || list.length(facts) + list.length(instructions) > 32
      || has_instruction
      && instructions == [],
    Error(InvalidReply),
  )
  let summary =
    "Facts: "
    <> string.join(facts, "; ")
    <> "\nInstructions: "
    <> string.join(instructions, "; ")
  use <- bool.guard(
    history.escaped_bytes(summary) > bytes
      || string.contains(summary, "\u{0000}")
      || string.contains(summary, "Journal confirmed file changes:")
      || string.contains(summary, "Tool outcomes:"),
    Error(InvalidReply),
  )
  let grounded = fn(quote, instruction) {
    string.trim(quote) != ""
    && list.any(source, fn(row) {
      case row {
        history.User(text) -> string.contains(text, quote)
        history.ModelReply(text, ..) ->
          !instruction && string.contains(text, quote)
        history.System(_) | history.ToolResult(..) -> False
      }
    })
  }
  case
    list.all(facts, grounded(_, False))
    && list.all(instructions, fn(quote) {
      grounded(quote, True) && list.any(user_words, string.contains(_, quote))
    })
  {
    True -> Ok(summary)
    False -> Error(InvalidReply)
  }
}

fn bytes(text: String) -> Int {
  bit_array.byte_size(bit_array.from_string(text))
}
