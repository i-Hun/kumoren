//// A hub that dictates, with a transcriber of the test.

import gleam/bit_array
import gleam/erlang/process.{type Subject}
import gleam/http.{Post}
import gleam/option.{Some}
import hub/context.{type Context, Context}
import hub/media
import hub/support
import models
import wisp.{type Request}
import wisp/simulate

/// 1000 microdollars for a second.
pub const minute_price = 60_000

/// The hub, with a transcriber that gives `answer` and reports each send.
pub fn dictating(
  context: Context,
  answer: Result(String, models.Interrupted),
  heard: Subject(BitArray),
) -> Context {
  let assert Ok(transcriber) =
    models.transcriber(
      model: "synthetic-transcriber",
      price_version: "test-1",
      minute_price:,
      send: fn(recording) {
        process.send(heard, recording)
        answer
      },
    )
  Context(
    ..context,
    media: media.Media(..context.media, transcriber: Some(transcriber)),
  )
}

/// One second of silence as a WAV file.
pub fn second() -> BitArray {
  let header = <<
    "RIFF",
    32_036:little-size(32),
    "WAVEfmt ",
    16:little-size(32),
    1:little-size(16),
    1:little-size(16),
    16_000:little-size(32),
    32_000:little-size(32),
    2:little-size(16),
    16:little-size(16),
    "data",
    32_000:little-size(32),
  >>
  bit_array.append(header, <<0:size(256_000)>>)
}

/// The recording from the holder of the token.
pub fn sending(recording: BitArray) -> Request {
  simulate.request(Post, "/api/v1/dictation")
  |> simulate.header("authorization", "Bearer " <> support.access_token)
  |> simulate.bit_array_body(recording)
}
