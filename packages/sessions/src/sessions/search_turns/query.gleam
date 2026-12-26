//// A literal search term. Count code points, as PostgreSQL does for the
//// excerpt: one long combining sequence must not defeat the bound.

import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string

pub opaque type Query {
  Query(text: String)
}

pub fn new(text: String) -> Option(Query) {
  use <- bool.guard(string.code_unit_size(text) > 800, None)
  let trimmed = string.trim(text)
  case
    trimmed == ""
    || string.contains(text, "\u{0000}")
    || list.length(string.to_utf_codepoints(text)) > 200
  {
    True -> None
    False -> Some(Query(trimmed))
  }
}

pub fn text(query: Query) -> String {
  query.text
}
