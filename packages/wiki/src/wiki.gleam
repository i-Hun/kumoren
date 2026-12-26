//// The wiki (ADR-0112): pages about projects and people over the memory records.
////
//// Who may see what is decided by the caller: every function takes the scopes
//// that the reader may see, and what is outside them is `NotFound`.

import gleam/bit_array
import gleam/bool
import gleam/crypto
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import pog
import storage
import wiki/store/read as reading
import wiki/store/write as writing
import wiki_page.{type Head, type Kind, type Page, type Sections} as page

pub type Refusal {
  /// Also what the reader may not see.
  NotFound
  Invalid(field: String)
  /// Another version was saved after the one that the person read.
  Overtaken
  /// The subject has a page already.
  Exists(id: String)
  /// A person deleted the page: no automatic writer makes it again.
  Deleted
  Failed(storage.Failure)
}

/// Where a page belongs and what it is about. `agent` is `""` for the pages of
/// every agent; team pages are of projects and of every agent.
pub type Subject {
  Subject(scope: String, kind: Kind, agent: String, title: String)
}

/// Pages that the reader may see, by title; with `query` those whose title or
/// statements hold every word of it.
pub fn pages(
  db: pog.Connection,
  scopes scopes: List(String),
  sections sections: Sections,
  query query: String,
  limit limit: Int,
) -> Result(List(Head), Refusal) {
  let words =
    string.split(string.replace(query, "\n", " "), " ")
    |> list.filter(fn(word) { word != "" })
    |> list.take(20)
  reading.pages(db, scopes, sections, words, limit)
  |> result.map_error(Failed)
}

/// One page with its history.
pub fn read(
  db: pog.Connection,
  id: String,
  scopes scopes: List(String),
  sections sections: Sections,
) -> Result(Page, Refusal) {
  case reading.page(db, id, scopes, sections) {
    Ok(Some(found)) -> Ok(found)
    Ok(None) -> Error(NotFound)
    Error(failure) -> Error(Failed(failure))
  }
}

/// A new page of a person. `statements` are texts with their sources.
pub fn create(
  db: pog.Connection,
  subject: Subject,
  statements: List(#(String, String)),
  person person: String,
) -> Result(String, Refusal) {
  use subject <- result.try(checked_subject(subject))
  use statements <- result.try(statements_of(statements))
  writing.create(db, claim(subject), statements, person)
  |> written
}

/// A new version by a person who read version `seen`. The caller has checked
/// that the person may write in `scopes`.
pub fn save(
  db: pog.Connection,
  id: String,
  scopes scopes: List(String),
  seen seen: Int,
  title title: String,
  statements statements: List(#(String, String)),
  person person: String,
) -> Result(Nil, Refusal) {
  use title <- result.try(title_of(title))
  use statements <- result.try(statements_of(statements))
  writing.save(db, id, scopes, seen, title, statements, person)
  |> written
}

/// The content is gone, and the subject gets no page again by itself.
pub fn delete(
  db: pog.Connection,
  id: String,
  scopes scopes: List(String),
) -> Result(Nil, Refusal) {
  writing.delete(db, id, scopes) |> written
}

/// What an automatic writer knows about a subject now. It makes the page or adds
/// a version; what a person wrote stays.
pub fn record(
  db: pog.Connection,
  subject: Subject,
  statements: List(#(String, String)),
) -> Result(String, Refusal) {
  use subject <- result.try(checked_subject(subject))
  use statements <- result.try(statements_of(statements))
  writing.record(db, claim(subject), statements)
  |> written
}

/// Append an excerpt already checked against its dated personal source. The
/// caller holds the evidence lock until this transaction commits. A replay,
/// withdrawal, deleted page or full page is not a change.
pub fn collect(
  tx: pog.Connection,
  subject: Subject,
  text: String,
  source: String,
  topic: String,
) -> Result(Bool, Refusal) {
  use <- bool.guard(
    !string.starts_with(subject.scope, "personal/"),
    Error(Invalid("scope")),
  )
  use subject <- result.try(checked_subject(subject))
  let text = string.trim(text)
  // Leave room for "[Superseded YYYY-MM-DD] " in a later manual save.
  use <- bool.guard(
    text == "" || !within(text, 1976) || source == "" || !within(source, 500),
    Error(Invalid("statements")),
  )
  let topic = string.trim(topic) |> string.lowercase
  writing.collect(tx, claim(subject), text, source, topic) |> written
}

/// Which of these scopes have the wiki on.
pub fn enabled(
  db: pog.Connection,
  scopes: List(String),
) -> Result(List(String), Refusal) {
  reading.enabled(db, scopes) |> result.map_error(Failed)
}

/// The caller has checked that the person may switch this scope.
pub fn switch(
  db: pog.Connection,
  scope: String,
  enabled: Bool,
) -> Result(Nil, Refusal) {
  writing.switch(db, scope, enabled) |> result.map_error(Failed)
}

fn written(done: Result(a, writing.Stopped)) -> Result(a, Refusal) {
  result.map_error(done, fn(stopped) {
    case stopped {
      writing.Missing -> NotFound
      writing.Overtaken -> Overtaken
      writing.Exists(id) -> Exists(id)
      writing.Deleted -> Deleted
      writing.Full -> Invalid("statements")
      writing.Broken(failure) -> Failed(failure)
    }
  })
}

fn checked_subject(subject: Subject) -> Result(Subject, Refusal) {
  use title <- result.try(title_of(subject.title))
  let team = string.starts_with(subject.scope, "team/")
  use <- bool.guard(team && subject.kind == page.Person, Error(Invalid("kind")))
  use <- bool.guard(team && subject.agent != "", Error(Invalid("agent")))
  use <- bool.guard(!within(subject.agent, 200), Error(Invalid("agent")))
  Ok(Subject(..subject, title:))
}

fn title_of(title: String) -> Result(String, Refusal) {
  let title = string.trim(title)
  case title != "" && within(title, 200) {
    True -> Ok(title)
    False -> Error(Invalid("title"))
  }
}

fn statements_of(
  statements: List(#(String, String)),
) -> Result(List(#(String, String)), Refusal) {
  let statements =
    list.map(statements, fn(one) { #(string.trim(one.0), string.trim(one.1)) })
  let fits = fn(text, most) { text != "" && within(text, most) }
  let valid =
    list.length(statements) <= writing.statement_limit
    && list.all(statements, fn(one) { fits(one.0, 2000) && fits(one.1, 500) })
  case valid {
    True -> Ok(statements)
    False -> Error(Invalid("statements"))
  }
}

// PostgreSQL counts code points, not graphemes. Short strings fit without
// scanning; for the rest, stop as soon as the limit is reached.
fn within(text: String, limit: Int) -> Bool {
  string.code_unit_size(text) <= limit || code_points_fit(<<text:utf8>>, limit)
}

fn code_points_fit(text: BitArray, left: Int) -> Bool {
  case text {
    <<>> -> True
    <<_:utf8_codepoint, rest:bytes>> if left > 0 ->
      code_points_fit(rest, left - 1)
    _ -> False
  }
}

/// The page of a subject. The digest is of the title as it was first given:
/// a new title moves no page.
fn claim(subject: Subject) -> writing.Claim {
  let title = string.lowercase(subject.title)
  let key =
    string.join(
      [subject.scope, page.kind_to_string(subject.kind), subject.agent, title],
      "\n",
    )
  writing.Claim(
    id: "wiki-" <> string.slice(hex(key), 0, 32),
    scope: subject.scope,
    kind: subject.kind,
    agent: subject.agent,
    title: subject.title,
    digest: hex(title),
  )
}

fn hex(text: String) -> String {
  crypto.hash(crypto.Sha256, <<text:utf8>>)
  |> bit_array.base16_encode
  |> string.lowercase
}
