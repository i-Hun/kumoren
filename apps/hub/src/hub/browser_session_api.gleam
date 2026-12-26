//// The session of a browser in the public API: how a person signs in here, the
//// sign-in of the local user, who is signed in, and the end of the session.

import gleam/bool
import gleam/crypto
import gleam/dynamic/decode
import gleam/json.{type Json}
import gleam/option.{None, Some}
import gleam/result
import hub/api_caller.{type Caller}
import hub/context.{type Context}
import hub/cookies
import hub/person_answers
import hub/record
import hub/reply
import hub/sign_in
import people.{type Person}
import rights
import wisp.{type Request, type Response}

const target = "api"

/// How a person signs in at this installation. It needs no sign-in.
pub fn ways(_request: Request, context: Context) -> Response {
  let fields = case context.company {
    None -> [#("kind", json.string("token"))]
    Some(_) -> [
      #("kind", json.string("company")),
      #("path", json.string(sign_in.app_path)),
      #("terminal_path", json.string(sign_in.terminal_path)),
    ]
  }
  reply.ok(fields, 200)
}

/// The local user signs in with their token. No form key is needed: a page of
/// another site knows no token, and it cannot send this content type without a
/// permission that the hub never gives.
pub fn sign_in(request: Request, context: Context) -> Response {
  let company = option.is_some(context.company)
  use <- bool.lazy_guard(company, fn() { reply.problem("company_sign_in", 409) })
  use body <- wisp.require_json(request)
  case decode.run(body, decode.at(["token"], decode.string)) {
    Error(_) -> reply.problem("invalid_body", 422)
    Ok(token) ->
      case
        crypto.secure_compare(<<token:utf8>>, <<context.access_token:utf8>>)
      {
        True -> start(request, context)
        False -> {
          record.refused(context, "sign_in", "sign_in/local")
          reply.problem("unauthorized", 401)
        }
      }
  }
}

fn start(request: Request, context: Context) -> Response {
  case people.sign_in_local(context.people) {
    Ok(people.SignedIn(person:, cookie:)) ->
      reply.ok(
        [
          #("person", person_json(person)),
          #("form_key", json.string(people.form_key(cookie))),
        ],
        200,
      )
      |> cookies.keep_session(request, context, cookie)
    Error(refusal) ->
      api_caller.refused(refusal, context, target) |> api_caller.answer
  }
}

/// The person, whether they administer the company, and the form key for their
/// next request. Whoever comes with the token needs no form key.
pub fn me(context: Context, caller: Caller) -> Response {
  let person = api_caller.person(caller)
  let form_key = case caller {
    api_caller.TokenHolder | api_caller.Program(..) -> None
    api_caller.Browser(visit:, ..) -> Some(visit.form_key)
  }
  case person_answers.is_administrator(rights.postgres(context.db), person.id) {
    Error(refusal) -> person_answers.refused(refusal)
    Ok(administrator) ->
      reply.ok(
        [
          #("person", person_json(person)),
          #("form_key", json.nullable(form_key, json.string)),
          #("administrator", json.bool(administrator)),
          // Without it there is no button to dictate.
          #("dictation", json.bool(option.is_some(context.media.transcriber))),
          #("speech", json.bool(option.is_some(context.media.speaker))),
        ],
        200,
      )
  }
}

/// Sign-out needs no live session or provider: the form key comes from the
/// cookie, and a repeat ends nothing twice.
pub fn sign_out(request: Request, context: Context) -> Response {
  let ended = {
    use shown <- result.try(api_caller.shown(request, context, target))
    case shown {
      api_caller.Token | api_caller.Secret(_) ->
        Error(api_caller.Refused(409, "no_browser_session"))
      api_caller.Cookie(cookie:) -> {
        use Nil <- result.try(api_caller.check_form_key(
          request,
          context,
          target,
          people.form_key(cookie),
        ))
        people.sign_out(context.people, cookie:)
        |> result.map_error(api_caller.refused(_, context, target))
      }
    }
  }
  case ended {
    Ok(Nil) -> wisp.response(204) |> cookies.clear_session(request, context)
    Error(refused) -> api_caller.answer(refused)
  }
}

/// `id` is the person in scopes and in "answered by".
fn person_json(person: Person) -> Json {
  json.object([
    #("id", json.string(person.id)),
    #("name", json.string(person.name)),
  ])
}
