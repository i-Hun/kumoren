//// The memory records in the public API: the own ones of a person and those of
//// their teams. `memory` decides who may do what; what a person may not see
//// looks to them as if it did not exist.

import gleam/bit_array
import gleam/crypto
import gleam/dynamic/decode
import gleam/json.{type Json}
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import hub/context.{type Context}
import hub/erase
import hub/memory_view
import hub/reply
import hub/turn_access
import memory
import memory_erasure
import people.{type Person}
import pog
import storage
import wiki_collection
import wisp.{type Request, type Response}

/// Every own record, which is also the export of the person.
pub fn index(
  _request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  memory.records(store(context), person: person.id)
  |> shown(context, person, missing: "unknown_memory", view: memory_view.listed)
}

/// The records of a team, for a member.
pub fn of_team(
  _request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  case values {
    // There is no record to name here.
    [team] ->
      memory.team_records(store(context), person: person.id, team:)
      |> shown(
        context,
        person,
        missing: "unknown_team",
        view: memory_view.listed,
      )
    _ -> wisp.not_found()
  }
}

/// The idempotency key and the person give the id, so a repeat adds nothing.
pub fn add(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  use key <- turn_access.require_key(request)
  use text <- field(request, "text")
  let digest = crypto.hash(crypto.Sha256, <<person.id:utf8, "\n", key:utf8>>)
  let id = record_id(digest)
  let added = {
    use tx <- personal(context, person.id)
    memory.add(memory.postgres(tx), person: person.id, record_id: id, text:)
  }
  case added {
    Ok(outcome) -> written(id, outcome)
    Error(refusal) -> refused(refusal)
  }
}

/// Replaces the text of an own record.
pub fn correct(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  case values {
    [id] -> set_text(request, context, person, None, id)
    _ -> wisp.not_found()
  }
}

/// Replaces the text of a team record, for whoever shared it or manages the
/// team.
pub fn correct_of_team(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  case values {
    [team, id] -> set_text(request, context, person, Some(team), id)
    _ -> wisp.not_found()
  }
}

/// Removes an own record for good. Copies in teams stay.
pub fn delete(
  _request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  case values {
    [id] -> remove(context, person, None, id)
    _ -> wisp.not_found()
  }
}

/// Removes the copy of a team. The original stays with its owner.
pub fn delete_of_team(
  _request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  case values {
    [team, id] -> remove(context, person, Some(team), id)
    _ -> wisp.not_found()
  }
}

/// The most records that a question gets.
const found_limit = 5

/// Searches the own records and those of every team of the person, or with
/// `team` only the ones of that team.
pub fn search(
  request: Request,
  context: Context,
  person: Person,
  _values: List(String),
) -> Response {
  use engine <- with_engine(context)
  use body <- wisp.require_json(request)
  let question = {
    use query <- decode.field("query", decode.string)
    use where <- decode.optional_field(
      "team",
      memory.Everywhere,
      decode.map(decode.string, memory.InTeam),
    )
    decode.success(#(query, where))
  }
  case decode.run(body, question) {
    Ok(#(query, where)) ->
      memory.search(
        context.db,
        engine,
        person: person.id,
        where:,
        query:,
        limit: found_limit,
      )
      |> shown(
        context,
        person,
        missing: "unknown_team",
        view: memory_view.found,
      )
    Error(_) -> reply.problem("invalid_body", 422)
  }
}

fn with_engine(
  context: Context,
  next: fn(memory.Engine) -> Response,
) -> Response {
  case context.memory_engine {
    Some(engine) -> next(engine)
    None -> reply.problem("memory_search_off", 404)
  }
}

/// It needs no idempotency key: a team gets one copy of a record.
pub fn share(
  request: Request,
  context: Context,
  person: Person,
  values: List(String),
) -> Response {
  case values {
    [id] -> {
      use team <- field(request, "team")
      let copy_id = record_id(crypto.strong_random_bytes(32))
      case
        memory.share(
          store(context),
          person: person.id,
          record_id: id,
          team:,
          copy_id:,
        )
      {
        Ok(copy) -> written(copy.record_id, copy.outcome)
        Error(refusal) -> refused(refusal)
      }
    }
    _ -> wisp.not_found()
  }
}

fn store(context: Context) -> memory.Store {
  memory.postgres(context.db)
}

fn record_id(bytes: BitArray) -> String {
  "mem-" <> string.lowercase(bit_array.base16_encode(bytes))
}

fn set_text(
  request: Request,
  context: Context,
  person: Person,
  team: Option(String),
  id: String,
) -> Response {
  use text <- field(request, "text")
  let write = fn(db) {
    memory.correct(memory.postgres(db), person.id, team, record_id: id, text:)
  }
  case team {
    Some(_) -> write(context.db)
    None -> {
      use tx <- personal(context, person.id)
      use changed <- result.try(
        memory_erasure.changes(tx, person.id, id, text)
        |> result.map_error(failure),
      )
      use Nil <- result.try(write(tx))
      case changed {
        True -> erase.memory_evidence(tx, [id]) |> result.map_error(failure)
        False -> Ok(Nil)
      }
    }
  }
  |> done(id)
}

fn remove(
  context: Context,
  person: Person,
  team: Option(String),
  id: String,
) -> Response {
  let write = fn(db) {
    memory.delete(memory.postgres(db), person.id, team, record_id: id)
  }
  case team {
    Some(_) -> write(context.db)
    None -> {
      use tx <- personal(context, person.id)
      use Nil <- result.try(write(tx))
      erase.memory_evidence(tx, [id]) |> result.map_error(failure)
    }
  }
  |> done(id)
}

fn personal(
  context: Context,
  person: String,
  work: fn(pog.Connection) -> Result(a, memory.Refusal),
) -> Result(a, memory.Refusal) {
  use tx <- storage.transaction(context.db, on_failure: failure)
  use Nil <- result.try(
    wiki_collection.lock_memory(tx, person) |> result.map_error(failure),
  )
  work(tx)
}

fn failure(reason: storage.Failure) -> memory.Refusal {
  case reason {
    storage.Unavailable -> memory.TryAgain("memory unavailable")
    storage.Constraint(_) | storage.Defect(_) ->
      memory.Failed(string.inspect(reason))
  }
}

/// The one text field that a body holds.
fn field(
  request: Request,
  name: String,
  next: fn(String) -> Response,
) -> Response {
  use body <- wisp.require_json(request)
  case decode.run(body, decode.at([name], decode.string)) {
    Ok(value) -> next(value)
    Error(_) -> reply.problem("invalid_body", 422)
  }
}

fn done(result: Result(Nil, memory.Refusal), id: String) -> Response {
  case result {
    Ok(Nil) -> reply.ok([#("id", json.string(id))], 200)
    Error(refusal) -> refused(refusal)
  }
}

fn written(id: String, outcome: memory.Outcome) -> Response {
  reply.ok(
    [
      #("id", json.string(id)),
      #("replayed", json.bool(outcome == memory.Repeated)),
    ],
    200,
  )
}

fn shown(
  result: Result(List(memory.Record), memory.Refusal),
  context: Context,
  person: Person,
  missing missing: String,
  view view: fn(memory_view.Reader, memory.Record) -> Json,
) -> Response {
  case result {
    Ok(records) ->
      case memory_view.reader(context, person, records) {
        Ok(reader) ->
          reply.ok([#("memories", json.array(records, view(reader, _)))], 200)
        Error(memory_view.NoAnswer) -> reply.problem("try_again", 503)
        Error(memory_view.Broken(detail:)) -> reply.defect("memory: " <> detail)
      }
    Error(memory.NotFound) -> reply.problem(missing, 404)
    Error(memory.Invalid(_) as refusal)
    | Error(memory.Denied as refusal)
    | Error(memory.IdReused as refusal)
    | Error(memory.IndexNotReady as refusal)
    | Error(memory.Deleted as refusal)
    | Error(memory.TryAgain(_) as refusal)
    | Error(memory.Failed(_) as refusal) -> refused(refusal)
  }
}

fn refused(refusal: memory.Refusal) -> Response {
  case refusal {
    memory.Invalid(field:) -> reply.problem("invalid_" <> field, 422)
    memory.NotFound -> reply.problem("unknown_memory", 404)
    memory.Denied -> reply.problem("forbidden", 403)
    memory.IdReused -> reply.problem("idempotency_key_reused", 409)
    memory.IndexNotReady -> reply.problem("memory_index_not_ready", 503)
    // A person's own request never gets it.
    memory.Deleted ->
      reply.defect("memory: a person was refused as their agent")
    memory.TryAgain(detail:) -> {
      wisp.log_warning("memory: " <> detail)
      reply.problem("try_again", 503)
    }
    memory.Failed(detail:) -> reply.defect("memory: " <> detail)
  }
}
