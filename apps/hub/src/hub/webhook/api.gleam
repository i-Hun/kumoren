//// Where the program of a key hears of its turns, and where a person hears of
//// the turns of their conversations, with what was told, in the public API
//// (ADR-0067). Whoever may change the key sets its address; a person sets their
//// own. The program of a key may read its list, so it finds what it missed.

import audit
import gleam/dynamic/decode
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import hub/api_caller.{type Caller, Browser, Program, TokenHolder}
import hub/context.{type Context}
import hub/key_answers
import hub/keys_api
import hub/record
import hub/reply
import people.{type Person}
import pog
import storage
import webhooks.{type Listed}
import wisp.{type Request, type Response}

/// Above it a reader in JavaScript loses digits.
const highest_number = 9_007_199_254_740_991

/// The address of a key and its notices after the number in the query.
pub fn read(
  request: Request,
  context: Context,
  caller: Caller,
  values: List(String),
) -> Response {
  use key_id <- keys_api.only(values)
  let answer = {
    use Nil <- result.try(may_read(context, caller, key_id))
    told(request, context, key_id)
  }
  key_answers.either(answer)
}

/// The address of the person and their notices after the number in the query.
pub fn read_own(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  told(request, context, webhooks.person_owner(person.id))
  |> key_answers.either
}

fn told(
  request: Request,
  context: Context,
  owner: String,
) -> Result(Response, Response) {
  use number <- result.try(after(request))
  use address <- result.try(
    webhooks.address(context.db, owner:)
    |> result.map_error(key_answers.not_stored),
  )
  use listed <- result.map(
    webhooks.after(context.db, owner:, number:)
    |> result.map_error(key_answers.not_stored),
  )
  let url = option.map(address, fn(address) { address.url })
  let failing = option.then(address, fn(address) { address.failing_since })
  reply.ok(
    [
      #("url", json.nullable(url, json.string)),
      #("failing_since", json.nullable(failing, json.string)),
      #("notifications", json.array(listed, view)),
    ],
    200,
  )
}

fn may_read(
  context: Context,
  caller: Caller,
  key_id: String,
) -> Result(Nil, Response) {
  case caller {
    Program(key:, ..) if key.id == key_id -> Ok(Nil)
    Program(..) -> Error(keys_api.unknown_key())
    TokenHolder | Browser(..) ->
      keys_api.may_change(context.db, api_caller.person(caller), key_id)
  }
}

fn after(request: Request) -> Result(Int, Response) {
  case list.key_find(wisp.get_query(request), "after") {
    Error(Nil) -> Ok(0)
    Ok(given) ->
      case int.parse(given) {
        Ok(number) if number >= 0 && number <= highest_number -> Ok(number)
        _ -> Error(reply.problem("invalid_after", 422))
      }
  }
}

/// The same fields as in the message, and whether it has arrived.
fn view(listed: Listed) -> Json {
  let delivery = case listed.delivery {
    webhooks.Delivered -> "delivered"
    webhooks.Pending -> "pending"
    webhooks.Missed -> "missed"
  }
  let about = case listed.about {
    webhooks.OfTurn(turn_id:, conversation:, team:) -> [
      #("conversation", json.string(conversation)),
      #("turn_id", json.string(turn_id)),
      ..case team {
        Some(team) -> [#("team", json.string(team))]
        None -> []
      }
    ]
    webhooks.OfCard(team:, task_id:, revision:) -> [
      #("team", json.string(team)),
      #("task_id", json.string(task_id)),
      #("revision", json.int(revision)),
    ]
  }
  let arrived = [#("delivery", json.string(delivery))]
  json.object([
    #("number", json.int(listed.number)),
    #("type", json.string(listed.event)),
    #("timestamp", json.string(listed.created_at)),
    ..list.append(about, arrived)
  ])
}

/// Each time the answer has a new secret, and the one before is worth nothing.
pub fn turn_on(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use key_id <- keys_api.only(values)
  use url <- key_answers.body(request, decode.at(["url"], decode.string))
  case context.webhooks {
    None -> reply.problem("notifications_off", 409)
    Some(settings) -> {
      use tx <- changing(context, person, key_id, "key.address_set")
      webhooks.turn_on(tx, settings, owner: key_id, url:)
      |> result.map(fn(secret) {
        reply.ok([#("secret", json.string(secret))], 200)
      })
      |> result.map_error(not_set)
    }
  }
}

/// A repeat changes nothing.
pub fn turn_off(
  _request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use key_id <- keys_api.only(values)
  use tx <- changing(context, person, key_id, "key.address_removed")
  webhooks.turn_off(tx, owner: key_id)
  |> result.replace(wisp.no_content())
  |> result.map_error(key_answers.not_stored)
}

/// As `turn_on`, for the conversations of the person.
pub fn turn_on_own(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  use url <- key_answers.body(request, decode.at(["url"], decode.string))
  case context.webhooks {
    None -> reply.problem("notifications_off", 409)
    Some(settings) -> {
      use tx <- changing_own(context, person, "person.address_set")
      let owner = webhooks.person_owner(person.id)
      webhooks.turn_on(tx, settings, owner:, url:)
      |> result.map(fn(secret) {
        reply.ok([#("secret", json.string(secret))], 200)
      })
      |> result.map_error(not_set)
    }
  }
}

/// A repeat changes nothing.
pub fn turn_off_own(
  _request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  use tx <- changing_own(context, person, "person.address_removed")
  webhooks.turn_off(tx, owner: webhooks.person_owner(person.id))
  |> result.replace(wisp.no_content())
  |> result.map_error(key_answers.not_stored)
}

/// The change of a person's own address and its entry in the action log.
fn changing_own(
  context: Context,
  person: Person,
  name: String,
  change: fn(pog.Connection) -> Result(Response, Response),
) -> Response {
  let answer = {
    use tx <- storage.transaction(
      context.db,
      on_failure: key_answers.not_stored,
    )
    use response <- result.try(change(tx))
    record.action(
      audit.Person(person.id),
      None,
      name,
      "person/" <> person.id,
      audit.Allowed,
    )
    |> audit.record_action(tx, _)
    |> result.replace(response)
    |> result.map_error(key_answers.not_stored)
  }
  key_answers.either(answer)
}

/// The change and its entry in the action log, for a key that this person may
/// change. The
/// address is not in the entry: a part of it may be a secret of the program.
fn changing(
  context: Context,
  person: Person,
  key_id: String,
  name: String,
  change: fn(pog.Connection) -> Result(Response, Response),
) -> Response {
  let answer = {
    use tx <- storage.transaction(
      context.db,
      on_failure: key_answers.not_stored,
    )
    use Nil <- result.try(keys_api.may_change(tx, person, key_id))
    use response <- result.try(change(tx))
    // Asked again: the key may have been revoked before the change took the row.
    use Nil <- result.try(keys_api.may_change(tx, person, key_id))
    key_answers.action(person, key_id, name)
    |> audit.record_action(tx, _)
    |> result.replace(response)
    |> result.map_error(key_answers.not_stored)
  }
  key_answers.either(answer)
}

fn not_set(reason: webhooks.NotSet) -> Response {
  case reason {
    webhooks.InvalidUrl -> reply.problem("invalid_url", 422)
    webhooks.HostNotListed -> reply.problem("host_not_listed", 422)
    webhooks.NotStored(failure) -> key_answers.not_stored(failure)
  }
}
