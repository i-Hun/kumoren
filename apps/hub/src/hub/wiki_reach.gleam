//// Which wikis a reader may see (ADR-0112). The API and the tools of a turn ask
//// here, so that both answer the same.

import gleam/bool
import gleam/list
import gleam/result
import gleam/string
import hub/context.{type Context}
import rights
import wiki

/// The switch of the whole installation. No scope of `rights` has this name.
pub const installation = "installation"

/// Nobody knows now what the person may see.
pub type Unread {
  RightsUnread(rights.Refusal)
  WikiUnread(wiki.Refusal)
}

pub fn personal(person: String) -> String {
  "personal/" <> person
}

pub fn installed(context: Context) -> Result(Bool, Unread) {
  wiki.enabled(context.db, [installation])
  |> result.map(fn(on) { on != [] })
  |> result.map_error(WikiUnread)
}

/// The team scopes in which the person may work.
pub fn teams(context: Context, person: String) -> Result(List(String), Unread) {
  rights.scopes(rights.postgres(context.db), person:, action: rights.Use)
  |> result.map(list.filter(_, string.starts_with(_, "team/")))
  |> result.map_error(RightsUnread)
}

/// Those of `scopes` whose wiki is on; none with the installation switch off.
pub fn on(
  context: Context,
  scopes: List(String),
) -> Result(List(String), Unread) {
  use installed <- result.try(installed(context))
  use <- bool.guard(!installed, Ok([]))
  wiki.enabled(context.db, scopes) |> result.map_error(WikiUnread)
}

pub fn detail(unread: Unread) -> String {
  "wiki: " <> string.inspect(unread)
}
