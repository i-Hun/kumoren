//// Dispatches streaming routes of the public API before Wisp handles the request.

import gleam/http/request.{type Request as HttpRequest} as http_request
import gleam/http/response.{type Response as HttpResponse}
import gleam/list
import gleam/option.{type Option, None, Some}
import hub/context.{type Context}
import hub/public_api.{AboutCaller, Answer, ForPrograms, Stream, WithoutSession}
import mist

/// The handler of the server: a streaming route goes to Mist, every other
/// request to `wisp_handler`.
pub fn mist_handler(
  wisp_handler: fn(HttpRequest(mist.Connection)) ->
    HttpResponse(mist.ResponseData),
  context: Context,
) -> fn(HttpRequest(mist.Connection)) -> HttpResponse(mist.ResponseData) {
  fn(request) {
    case stream(http_request.path_segments(request)) {
      Some(#(run, values)) -> run(request, context, values)
      None -> wisp_handler(request)
    }
  }
}

fn stream(
  segments: List(String),
) -> Option(
  #(
    fn(HttpRequest(mist.Connection), Context, List(String)) ->
      HttpResponse(mist.ResponseData),
    List(String),
  ),
) {
  case segments {
    ["api", "v1", ..path] ->
      list.find_map(public_api.routes(), fn(route) {
        case route.run {
          Stream(run) ->
            public_api.values(route.path, path)
            |> option.map(fn(values) { #(run, values) })
            |> option.to_result(Nil)
          Answer(_) | AboutCaller(_) | ForPrograms(_) | WithoutSession(_) ->
            Error(Nil)
        }
      })
      |> option.from_result
    _ -> None
  }
}
