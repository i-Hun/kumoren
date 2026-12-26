//// A hub that reads text aloud, with a speaker of the test.

import gleam/option.{Some}
import hub/context.{type Context, Context}
import hub/media
import model_media
import models

pub fn speaking(
  context: Context,
  answer: Result(BitArray, models.Interrupted),
) -> Context {
  let assert Ok(speaker) =
    model_media.speaker(
      model: "synthetic-speaker",
      price_version: "test-1",
      character_price: 15_000_000,
      send: fn(_) { answer },
    )
  Context(
    ..context,
    media: media.Media(..context.media, speaker: Some(speaker)),
  )
}
