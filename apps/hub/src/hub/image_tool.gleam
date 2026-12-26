//// The tool `generate_image` of a turn: a description becomes an image, which
//// is paid like a model request and kept as a file that the agent gives to the
//// person (ADR-0108). A call that is run again makes no second image.

import files
import gleam/bit_array
import gleam/crypto
import gleam/dynamic/decode
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/held_call.{type Call}
import hub/history_api
import hub/model_choice
import hub/model_meter
import hub/reply
import hub/send_reply
import hub/turn_access
import model_media
import wisp.{type Response}

pub const tool = "generate_image"

const shape_text =
  "not done: the arguments must be an object with the string \"prompt\" alone"

/// Runs a call that the grant of the turn has.
pub fn run(
  context: Context,
  drawer: model_media.Drawer,
  call: Call,
) -> Response {
  use right <- turn_access.require_claim(context, call.grant)
  let decoder = {
    use prompt <- decode.field("prompt", decode.string)
    decode.success(prompt)
  }
  case json.parse(call.arguments, decoder) {
    Error(_) -> send_reply.done(shape_text)
    Ok(prompt) -> {
      use context <- model_choice.require(context, call.grant)
      // The same for the same call of this turn, so a repeat finds its file.
      let id = digest(call.grant.turn_id <> "\n" <> call.id)
      case made(context, call, "image-" <> string.slice(id, 0, 12)) {
        Error(refusal) -> send_reply.done(not_kept(refusal))
        Ok(#(_, Some(file))) -> send_reply.done(done(file))
        Ok(#(name, None)) ->
          draw(context, drawer, call, right.person, id:, name:, prompt:)
      }
    }
  }
}

fn digest(text: String) -> String {
  crypto.hash(crypto.Sha256, <<text:utf8>>)
  |> bit_array.base16_encode
  |> string.lowercase
}

/// The image that this call has made before, if it has.
fn made(
  context: Context,
  call: Call,
  name: String,
) -> Result(#(String, Option(files.File)), files.Refusal) {
  use found <- result.map(files.list(
    context.db,
    session_id: call.grant.session_id,
  ))
  let same =
    list.find(found, fn(file) {
      file.turn_id == Some(call.grant.turn_id)
      && string.starts_with(file.name, name <> ".")
    })
  #(name, option.from_result(same))
}

fn draw(
  context: Context,
  drawer: model_media.Drawer,
  call: Call,
  person: String,
  id id: String,
  name name: String,
  prompt prompt: String,
) -> Response {
  let drawn =
    model_media.draw(
      model_meter.claimed(context.db, call.grant),
      drawer,
      request_id: "image-" <> string.slice(id, 0, 32),
      turn_id: call.grant.turn_id,
      account: context.account,
      period: context.period,
      prompt:,
      turn_limit_micro: context.turn_limit_micro,
      turn_request_limit: context.turn_request_limit,
    )
  case drawn {
    Error(refusal) -> refused(refusal)
    Ok(model_media.Drawing(content:, extension:, unsettled:)) -> {
      case unsettled {
        None -> Nil
        Some(reason) -> wisp.log_error("image not settled: " <> reason)
      }
      keep(context, call, person, name <> "." <> extension, content)
    }
  }
}

/// The content is in the bucket before the turn is locked, as for any file that
/// an agent gives.
fn keep(
  context: Context,
  call: Call,
  person: String,
  name: String,
  content: BitArray,
) -> Response {
  let uploaded =
    files.upload(
      context.db,
      context.bucket,
      session_id: call.grant.session_id,
      person_id: person,
      turn_id: Some(call.grant.turn_id),
      name:,
      content:,
    )
  case uploaded {
    Error(refusal) -> send_reply.done(not_kept(refusal))
    Ok(uploaded) -> {
      use tx, _ <- history_api.with_claim(context, call.grant, answer)
      Ok(files.keep(tx, uploaded))
    }
  }
}

fn answer(kept: Result(files.File, files.Refusal)) -> Response {
  case kept {
    Ok(file) -> send_reply.done(done(file))
    Error(refusal) -> send_reply.done(not_kept(refusal))
  }
}

fn done(file: files.File) -> String {
  "made "
  <> file.name
  <> ", "
  <> int.to_string(file.bytes)
  <> " bytes, file ID "
  <> file.id
  <> ". The person gets it with this turn. To look at it yourself, copy it with get_file and view it."
}

fn not_kept(refusal: files.Refusal) -> String {
  case refusal {
    files.NoRoom ->
      "not done: the files of this person take 1 GB, so the image was not kept"
    files.TryAgain -> "not done: the image was not kept, try a new call later"
    files.InvalidName | files.Empty | files.TooLarge ->
      "not done: no usable image"
    files.Failed(detail:) -> {
      wisp.log_error("image not kept: " <> detail)
      "not done: the image was not kept"
    }
  }
}

fn refused(refusal: model_media.Refusal) -> Response {
  case refusal {
    model_media.InvalidRequest ->
      send_reply.done("not done: the description is empty or too long")
    model_media.LimitReached ->
      send_reply.done(
        "not done: a spend limit or the limit of this turn is reached",
      )
    model_media.AlreadyRequested ->
      send_reply.done(
        "not done: this call was already paid for and its image is lost. A new call makes a new one",
      )
    model_media.TryAgain -> reply.problem("try_again", 503)
    model_media.NotPaid(detail:) -> {
      wisp.log_warning("image not paid: " <> detail)
      send_reply.done("not done: this turn may not make images")
    }
    model_media.NoAnswer(code:) -> {
      wisp.log_warning("no image: " <> code)
      send_reply.done(
        "not done: the image server gave no image ("
        <> code
        <> "); the price may have been charged",
      )
    }
  }
}
