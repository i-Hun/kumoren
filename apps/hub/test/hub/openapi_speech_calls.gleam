//// The calls of the operation that reads a text aloud: success and each error.

import gleam/http.{Post}
import gleam/json
import gleam/option.{None}
import gleam/string
import hub/api_session_support
import hub/context.{type Context, Context}
import hub/media
import hub/openapi.{type Operation}
import hub/openapi_broken as broken
import hub/openapi_calls
import hub/speech_support
import hub/support
import models
import wisp.{type Request}
import wisp/simulate

fn sending(text: String) -> Request {
  with_body(json.object([#("text", json.string(text))]))
}

fn with_body(body: json.Json) -> Request {
  simulate.request(Post, "/api/v1/speech")
  |> simulate.header("authorization", "Bearer " <> support.access_token)
  |> simulate.json_body(body)
}

pub fn speech_operation(of: Operation) -> Nil {
  use db <- support.with_database
  let context =
    speech_support.speaking(support.hub(db, None), Ok(<<"sound":utf8>>))
  let request = sending("Hello")
  let try = fn(context: Context, status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  let lost =
    speech_support.speaking(
      context,
      Error(models.Interrupted(models.Lost("timeout"))),
    )
  let silent =
    Context(..context, media: media.Media(..context.media, speaker: None))
  use away <- broken.database_away(context)
  let unavailable = try(away, 503, request)
  use defect <- broken.database_defect(context)
  openapi_calls.covered(of, [
    unavailable,
    try(defect, 500, request),
    try(context, 200, request),
    try(context, 400, openapi_calls.raw(request, "{")),
    try(context, 401, openapi_calls.without_token(request)),
    try(context, 403, api_session_support.without_form_key(context, request)),
    try(silent, 409, request),
    try(context, 413, sending(string.repeat("a", 300_000))),
    try(context, 415, simulate.string_body(request, "Hello")),
    try(context, 422, sending("")),
    try(lost, 502, request),
  ])
}
