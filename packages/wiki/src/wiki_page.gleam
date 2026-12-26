//// What a page of the wiki is.

import gleam/time/timestamp.{type Timestamp}

pub type Kind {
  Project
  Person
}

/// Which sections of a personal wiki a reader takes.
pub type Sections {
  /// Every section: the person themself.
  EverySection
  /// The pages of every agent and the section of this one, `""` for none.
  SectionOf(agent: String)
}

/// One page as a list shows it. `scope` is `personal/<person>` or `team/<name>`.
pub type Head {
  Head(
    id: String,
    scope: String,
    kind: Kind,
    agent: String,
    title: String,
    version: Int,
    confirmed_at: Timestamp,
  )
}

/// One claim of a page, and where it is from.
pub type Statement {
  Statement(text: String, source: String, by_person: Bool)
}

/// `author` is the person who wrote it, `""` for an automatic writer.
pub type Version {
  Version(
    number: Int,
    author: String,
    title: String,
    written_at: Timestamp,
    statements: List(Statement),
  )
}

/// `history` has the newest version first.
pub type Page {
  Page(head: Head, history: List(Version))
}

pub fn kind_to_string(kind: Kind) -> String {
  case kind {
    Project -> "project"
    Person -> "person"
  }
}

/// A text that names no kind.
pub type UnknownKind {
  UnknownKind
}

pub fn kind_from_string(kind: String) -> Result(Kind, UnknownKind) {
  case kind {
    "project" -> Ok(Project)
    "person" -> Ok(Person)
    _ -> Error(UnknownKind)
  }
}
