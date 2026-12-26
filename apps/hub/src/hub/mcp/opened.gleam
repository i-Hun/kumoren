//// A tool that opens an address opens only one that a person wrote or that its
//// server showed. A page that tells the model to put what it knows into an address
//// gets nothing, because nobody has shown that address before.

import gleam/bool
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import hub/context.{type Context}
import hub/file_api
import hub/held_call.{type Call}
import hub/mcp/free_call
import hub/previous_result
import hub/reply
import hub/send_reply
import mcp_calls
import mcp_hub
import sessions
import wisp.{type Response}

const unknown_text =
  "not opened: neither the person nor this server has shown this address in the conversation. Open one that you have read, letter by letter, search for the page, or ask the person for its address"

/// What the model reads about such a tool before it calls it.
pub fn rule(tool: mcp_hub.Tool) -> String {
  case tool.opens, mcp_hub.asks(tool.mode) {
    Some(argument), False ->
      "\nTake `"
      <> argument
      <> "` as it is from the words of the person or from an answer of this server. Any other address is refused."
      <> one_only(tool, argument)
    Some(_), True | None, _ -> ""
  }
}

fn one_only(tool: mcp_hub.Tool, argument: String) -> String {
  let kind = decode.at(["properties", argument, "type"], decode.string)
  case json.parse(tool.input_schema, kind) {
    Ok("array") -> " Give one address in a call: a list of one."
    Ok(_) | Error(_) -> ""
  }
}

/// `next` gets the address that the call opens, if its tool opens one.
pub fn checked(
  context: Context,
  call: Call,
  tool: mcp_hub.Tool,
  next: fn(Option(String)) -> Response,
) -> Response {
  case tool.opens {
    None -> next(None)
    Some(argument) ->
      case address(call, tool) {
        None ->
          send_reply.done(
            "not opened: `" <> argument <> "` must be one address",
          )
        Some(address) -> {
          use <- known(context, call, tool.server, address)
          next(Some(address))
        }
      }
  }
}

/// Keeps what the server showed in its answer to a call that a person allowed.
pub fn shown(
  context: Context,
  call: Call,
  tool: mcp_hub.Tool,
  outcome: mcp_calls.Outcome,
) -> Nil {
  case outcome {
    mcp_calls.Answered(text: result) -> {
      let kept =
        mcp_calls.keep_answer(
          context.db,
          turn_id: call.grant.turn_id,
          call_id: call.id,
          tool: call.tool,
          arguments: call.arguments,
          session_id: call.grant.session_id,
          address: address(call, tool),
          result:,
        )
      case kept {
        Ok(Nil) -> Nil
        Error(refusal) ->
          wisp.log_error("mcp answer not kept: " <> string.inspect(refusal))
      }
    }
    mcp_calls.Refused(_)
    | mcp_calls.Failed
    | mcp_calls.NoAnswer
    | mcp_calls.Rejected(_) -> Nil
  }
}

/// The argument is the address, or a list with one. A longer list would give the
/// model that many more choices within the limit of calls of a turn.
fn address(call: Call, tool: mcp_hub.Tool) -> Option(String) {
  use argument <- option.then(tool.opens)
  let listed =
    decode.list(decode.string)
    |> decode.then(fn(addresses) {
      case addresses {
        [address] -> decode.success(address)
        [] | [_, _, ..] -> decode.failure("", "one address")
      }
    })
  let one = decode.one_of(decode.string, [listed])
  json.parse(call.arguments, decode.at([argument], one))
  |> option.from_result
}

fn known(
  context: Context,
  call: Call,
  server: String,
  address: String,
  next: fn() -> Response,
) -> Response {
  let session_id = call.grant.session_id
  case sessions.read_session(context.turns, session_id:) {
    Error(refusal) -> reply.refuse(refusal)
    Ok(entries) -> {
      let written =
        list.filter_map(entries, fn(entry) {
          use <- bool.guard(
            entry.correction == Some(sessions.Cancelled),
            Error(Nil),
          )
          previous_result.by_people(entry.text) |> file_api.without_files |> Ok
        })
      case
        mcp_calls.may_open(context.db, session_id:, server:, address:, written:)
      {
        Error(refusal) -> free_call.refused(refusal)
        Ok(may) -> {
          use <- bool.lazy_guard(may, next)
          held_call.refuse(context, call, "unknown_address", unknown_text)
        }
      }
    }
  }
}
