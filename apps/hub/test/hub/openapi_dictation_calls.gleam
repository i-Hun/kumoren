//// The calls of the operation that writes down a recording: success and each
//// error.

import gleam/erlang/process
import gleam/option.{None}
import hub/api_session_support
import hub/context.{Context}
import hub/dictation_support as dictation
import hub/media
import hub/openapi.{type Operation}
import hub/openapi_broken as broken
import hub/openapi_calls
import hub/support
import models

pub fn dictation_operation(of: Operation) -> Nil {
  use db <- support.with_database
  let heard = process.new_subject()
  let context = dictation.dictating(support.hub(db, None), Ok("Hello"), heard)
  let request = dictation.sending(dictation.second())
  let try = fn(context, status, request) {
    openapi_calls.expect(context, of, status, request)
  }
  let lost = Error(models.Interrupted(models.Lost("timeout")))
  let over = <<0:size({ { models.recording_byte_limit + 1 } * 8 })>>
  use away <- broken.database_away(context)
  let unavailable = try(away, 503, request)
  use defect <- broken.database_defect(context)
  openapi_calls.covered(of, [
    unavailable,
    try(defect, 500, request),
    try(context, 200, request),
    try(context, 401, openapi_calls.without_token(request)),
    try(context, 403, api_session_support.without_form_key(context, request)),
    try(
      Context(..context, media: media.Media(..context.media, transcriber: None)),
      409,
      request,
    ),
    try(context, 413, dictation.sending(over)),
    try(context, 422, dictation.sending(<<"a recording":utf8>>)),
    try(dictation.dictating(context, lost, heard), 502, request),
  ])
}
