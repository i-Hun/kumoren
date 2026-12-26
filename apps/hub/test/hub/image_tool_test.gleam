//// The tool `generate_image` of a turn: the image arrives as a file of the
//// conversation, its price is counted, and a repeat makes no second one.

import files
import gleam/erlang/process.{type Subject}
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/context.{type Context, Context}
import hub/media
import hub/send_support
import hub/spending
import hub/support.{type Turn}
import model_media
import pog

const png = <<0x89, "PNG\r\n":utf8, 0x1A, "\n":utf8, "pixels":utf8>>

fn drawing(
  context: Context,
  model: String,
  price: Int,
  asked: Subject(String),
) -> Context {
  let assert Ok(drawer) =
    model_media.drawer(
      model:,
      price_version: "test-1",
      image_price: price,
      send: fn(prompt) {
        process.send(asked, prompt)
        Ok(png)
      },
    )
  Context(..context, media: media.Media(..context.media, drawer: Some(drawer)))
}

fn hub(run: fn(Context, pog.Connection) -> Nil) -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  support.drain(context)
  run(context, db)
}

fn start(context: Context) -> #(String, Turn) {
  let session = support.fresh("image")
  #(session, support.claimed(context, session))
}

fn generate(
  context: Context,
  turn: Turn,
  call_id: String,
  arguments: String,
) -> #(Int, String) {
  support.call(context, turn, turn.token, "send", "send", [
    #("call_id", json.string(call_id)),
    #("tool", json.string("generate_image")),
    #("arguments", json.string(arguments)),
  ])
}

pub fn an_image_arrives_as_a_file_and_is_counted_test() -> Nil {
  use context, db <- hub
  let asked = process.new_subject()
  let model = support.fresh("painter")
  let context = drawing(context, model, 40_000, asked)
  let #(session, turn) = start(context)
  let arguments = "{\"prompt\":\"a fox\"}"
  let answer = send_support.content(generate(context, turn, "c1", arguments))
  let assert Ok([file]) = files.list(db, session_id: session)
  assert file.turn_id == Some(turn.id)
  assert string.starts_with(file.name, "image-")
  assert string.ends_with(file.name, ".png")
  assert string.contains(answer, file.name)
  assert string.contains(answer, file.id)
  let assert Ok(Some(kept)) =
    files.read(db, context.bucket, session_id: session, file_id: file.id)
  assert kept.content == png
  // The same call again, as after a crash, neither sends nor keeps a second.
  assert send_support.content(generate(context, turn, "c1", arguments))
    == answer
  assert files.list(db, session_id: session) == Ok([file])
  assert support.count(asked) == 1
  let assert Ok(report) = spending.report(db)
  let assert [line] =
    string.split(report, "\n")
    |> list.filter(string.starts_with(_, model))
  assert line == model <> "  1  40000  0"
}

pub fn over_the_limit_of_the_turn_nothing_is_sent_test() -> Nil {
  use context, db <- hub
  let asked = process.new_subject()
  let price = context.turn_limit_micro + 1
  let context = drawing(context, support.fresh("painter"), price, asked)
  let #(session, turn) = start(context)
  let answer =
    send_support.content(generate(context, turn, "c1", "{\"prompt\":\"a\"}"))
  assert answer
    == "not done: a spend limit or the limit of this turn is reached"
  assert files.list(db, session_id: session) == Ok([])
  assert support.count(asked) == 0
}

pub fn without_an_image_server_there_is_no_tool_test() -> Nil {
  use context, _db <- hub
  let #(_, turn) = start(context)
  let #(status, _) = generate(context, turn, "c1", "{\"prompt\":\"a fox\"}")
  assert status == 403
}
