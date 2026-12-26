//// What the public API of the wiki reads and shows.

import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp.{type Timestamp}
import hub/context.{type Context}
import people.{type Person}
import rights
import wiki_page.{type Head, type Statement, type Version, Head} as page

pub fn kind_decoder() -> Decoder(page.Kind) {
  use text <- decode.then(decode.string)
  case page.kind_from_string(text) {
    Ok(kind) -> decode.success(kind)
    Error(page.UnknownKind) -> decode.failure(page.Project, "Kind")
  }
}

/// The submitted sources, before comparison with the current version.
pub fn statements_decoder() -> Decoder(List(#(String, String))) {
  decode.list({
    use text <- decode.field("text", decode.string)
    use source <- decode.optional_field("source", "", decode.string)
    decode.success(#(text, source))
  })
}

pub fn switch(enabled: Bool, may: Result(Nil, rights.Refusal)) -> Json {
  json.object([
    #("enabled", json.bool(enabled)),
    #("may_change", json.bool(may == Ok(Nil))),
  ])
}

pub fn team_name(scope: String) -> String {
  string.replace(scope, "team/", "")
}

pub fn head(of: Head) -> Json {
  json.object(head_fields(of))
}

pub fn head_fields(head: Head) -> List(#(String, Json)) {
  let Head(id:, scope:, kind:, agent:, title:, version:, confirmed_at:) = head
  let team = case scope {
    "team/" <> name -> Some(name)
    _ -> None
  }
  [
    #("id", json.string(id)),
    #("team", json.nullable(team, json.string)),
    #("kind", json.string(page.kind_to_string(kind))),
    #("agent", json.string(agent)),
    #("title", json.string(title)),
    #("version", json.int(version)),
    #("confirmed_at", date(confirmed_at)),
  ]
}

/// `author` is null for an automatic version, and the name of a person who is
/// gone is empty.
pub fn version(context: Context, reader: Person, of: Version) -> Json {
  let author = case of.author {
    "" -> None
    id if id == reader.id -> Some(reader.name)
    id ->
      people.find_person(context.people, person_id: id)
      |> result.map(fn(found) { found.name })
      |> result.unwrap("")
      |> Some
  }
  json.object([
    #("version", json.int(of.number)),
    #("author", json.nullable(author, json.string)),
    #("title", json.string(of.title)),
    #("written_at", date(of.written_at)),
    #("statements", json.array(of.statements, statement_json)),
  ])
}

fn statement_json(statement: Statement) -> Json {
  json.object([
    #("text", json.string(statement.text)),
    #("source", json.string(statement.source)),
    #("by_person", json.bool(statement.by_person)),
  ])
}

fn date(at: Timestamp) -> Json {
  json.string(timestamp.to_rfc3339(at, calendar.utc_offset))
}
