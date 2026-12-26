//// The keys of programs in the public API (ADR-0065): who sees them, changes
//// their limit and ends them. A person has their own. Whoever manages a team
//// sees and ends its keys, and an administrator those of everybody. `new_key_api`
//// makes them.

import api_keys.{type Listed}
import audit
import gleam/bool
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import hub/api_caller
import hub/context.{type Context}
import hub/key_answers
import hub/person_answers
import hub/reply
import people.{type Person}
import pog
import rights
import storage
import usage
import webhooks
import wisp.{type Request, type Response}

pub fn index(
  _request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  let answer = {
    use away <- result.try(works_while_away(context, person))
    use management <- result.try(management(context.db, person))
    use all <- result.try(visible(context.db, person, management))
    let accounts = list.map(all, fn(listed) { api_keys.account(listed.key.id) })
    use used <- result.try(
      usage.used(context.db, accounts, context.period)
      |> result.map_error(key_answers.not_stored),
    )
    let #(own, managed) =
      list.partition(all, fn(listed) { is_own(listed.key, person) })
    use names <- result.map(names(context, person, managed))
    let keys = json.array(_, view(_, used, names))
    reply.ok(
      [
        #("works_while_away", json.bool(away)),
        #("keys", keys(own)),
        #(
          "makes_team_keys",
          json.bool(management.team_creation == rights.Permitted),
        ),
        #("managed", keys(managed)),
      ],
      200,
    )
  }
  key_answers.either(answer)
}

/// Without this permission a program or a trigger works only while the person is
/// signed in or was a moment ago.
pub fn works_while_away(
  context: Context,
  person: Person,
) -> Result(Bool, Response) {
  let alone = context.company == None || person.id == people.local_user.id
  use <- bool.guard(alone, Ok(True))
  people.background(context.people, context.company).grant(person.id)
  |> result.map(fn(grant) { grant == people.Given })
  |> result.map_error(not_known(_, context))
}

fn visible(
  db: pog.Connection,
  person: Person,
  management: rights.Management,
) -> Result(List(Listed), Response) {
  case management.team_creation {
    rights.Permitted -> api_keys.of_everybody(db)
    rights.NotPermitted -> {
      let teams = list.map(management.teams, api_keys.Team)
      api_keys.of_owners(db, [api_keys.Person(person.id), ..teams])
    }
  }
  |> result.map_error(key_answers.trouble)
}

/// What the owners are called. Only an administrator sees keys of other people.
fn names(
  context: Context,
  person: Person,
  managed: List(Listed),
) -> Result(Dict(String, String), Response) {
  let of_people =
    list.any(managed, fn(listed) {
      case listed.key.owner {
        api_keys.Person(_) -> True
        api_keys.Team(_) -> False
      }
    })
  use <- bool.guard(!of_people, Ok(dict.from_list([#(person.id, person.name)])))
  people.everybody(context.people)
  |> result.map(fn(everybody) {
    list.map(everybody, fn(one) { #(one.person.id, one.person.name) })
    |> dict.from_list
  })
  |> result.map_error(not_known(_, context))
}

/// Changes the limit of a key: the person of their own, an administrator that of
/// a team. What it has spent already still counts.
pub fn change(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use id <- only(values)
  use limit <- key_answers.body(request, decode.at(["limit_micro"], decode.int))
  use <- key_answers.valid(key_answers.is_limit(limit), "invalid_limit")
  let changed = {
    use tx <- storage.transaction(
      context.db,
      on_failure: key_answers.not_stored,
    )
    use Nil <- result.try(may_change(tx, person, id))
    key_answers.set_limit(tx, context, person, id, "key.limit", limit)
    |> result.replace(wisp.no_content())
  }
  key_answers.either(changed)
}

/// An error unless this person may change the limit and the notifications of a
/// key: the person of their own, an administrator those of a team. Nobody
/// changes a revoked one.
pub fn may_change(
  db: pog.Connection,
  person: Person,
  id: String,
) -> Result(Nil, Response) {
  use #(key, state) <- result.try(find(db, id))
  use may <- result.try(case key.owner {
    api_keys.Person(_) -> Ok(is_own(key, person))
    api_keys.Team(_) ->
      management(db, person)
      |> result.map(fn(management) {
        management.team_creation == rights.Permitted
      })
  })
  case may && state != api_keys.Revoked {
    True -> Ok(Nil)
    False -> Error(unknown_key())
  }
}

/// A repeat changes nothing.
pub fn revoke(
  _request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  use id <- only(values)
  let revoked = {
    use tx <- storage.transaction(
      context.db,
      on_failure: key_answers.not_stored,
    )
    use #(key, _) <- result.try(find(tx, id))
    use may <- result.try(may_revoke(tx, person, key))
    use <- bool.guard(!may, Error(unknown_key()))
    use revoked <- result.try(
      api_keys.revoke(tx, key_id: id) |> result.map_error(key_answers.trouble),
    )
    case revoked {
      None -> Error(unknown_key())
      Some(api_keys.RevokedBefore) -> Ok(wisp.no_content())
      Some(api_keys.RevokedNow) -> {
        use Nil <- result.try(
          webhooks.turn_off(tx, owner: id)
          |> result.map_error(key_answers.not_stored),
        )
        key_answers.action(person, id, "key.revoked")
        |> audit.record_action(tx, _)
        |> result.replace(wisp.no_content())
        |> result.map_error(key_answers.not_stored)
      }
    }
  }
  key_answers.either(revoked)
}

fn may_revoke(
  db: pog.Connection,
  person: Person,
  key: api_keys.Key,
) -> Result(Bool, Response) {
  use <- bool.guard(is_own(key, person), Ok(True))
  use management <- result.map(management(db, person))
  management.team_creation == rights.Permitted
  || case key.owner {
    api_keys.Person(_) -> False
    api_keys.Team(name:) -> list.contains(management.teams, name)
  }
}

fn is_own(key: api_keys.Key, person: Person) -> Bool {
  key.owner == api_keys.Person(person.id)
}

fn management(
  db: pog.Connection,
  person: Person,
) -> Result(rights.Management, Response) {
  rights.management(rights.postgres(db), person: person.id)
  |> result.map_error(person_answers.refused)
}

fn find(
  db: pog.Connection,
  id: String,
) -> Result(#(api_keys.Key, api_keys.State), Response) {
  use found <- result.try(
    api_keys.find(db, key_id: id) |> result.map_error(key_answers.trouble),
  )
  option.to_result(found, unknown_key())
}

fn view(
  listed: Listed,
  used: List(#(String, Int, Int)),
  names: Dict(String, String),
) -> Json {
  let account = api_keys.account(listed.key.id)
  let money: Option(#(String, Int, Int)) =
    list.find(used, fn(row) { row.0 == account })
    |> option.from_result
  let #(owner, owner_name) = case listed.key.owner {
    api_keys.Person(id:) -> #(
      "person/" <> id,
      dict.get(names, id) |> result.unwrap(id),
    )
    api_keys.Team(name:) -> #("team/" <> name, name)
  }
  let state = case listed.state {
    api_keys.Works -> "works"
    api_keys.Expired -> "expired"
    // Such a key is not in the list.
    api_keys.Revoked -> "revoked"
  }
  let time = key_answers.time
  json.object([
    #("id", json.string(listed.key.id)),
    #("name", json.string(listed.key.name)),
    #("owner", json.string(owner)),
    #("owner_name", json.string(owner_name)),
    #("team", json.nullable(listed.key.team, json.string)),
    #("agent", json.nullable(listed.key.agent, json.string)),
    #("created_at", time(listed.created_at)),
    #("expires_at", time(listed.expires_at)),
    #("used_at", json.nullable(listed.used_at, time)),
    #("state", json.string(state)),
    #("limit_micro", json.nullable(money, fn(row) { json.int(row.1) })),
    #("used_micro", json.nullable(money, fn(row) { json.int(row.2) })),
  ])
}

/// Goes on with the one value of the address.
pub fn only(values: List(String), next: fn(String) -> Response) -> Response {
  case values {
    [id] -> next(id)
    _ -> wisp.not_found()
  }
}

/// The answer for a key that is not there or not for this person.
pub fn unknown_key() -> Response {
  reply.problem("unknown_key", 404)
}

fn not_known(refusal: people.Refusal, context: Context) -> Response {
  api_caller.answer(api_caller.refused(refusal, context, "api"))
}
