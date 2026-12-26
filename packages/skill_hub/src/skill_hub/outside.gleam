//// What comes with a package from outside, and what an import of it gives.

import gleam/option.{type Option, None, Some}
import gleam/string
import gleam/time/timestamp.{type Timestamp}
import skill_hub/domain.{type File}

/// One file of an outside package, as the archive holds it: nothing is opened,
/// followed or run.
pub type Entry {
  Entry(path: String, content: Content)
}

pub type Content {
  Regular(bytes: BitArray)
  /// A symbolic or hard link, a device or anything else that is not a file.
  Link
}

/// What an import keeps and what it leaves out.
pub type Package {
  Package(
    skills: List(Packaged),
    left_out: List(LeftOut),
    servers: List(Server),
  )
}

pub type Packaged {
  Packaged(name: String, root: String, files: List(File))
}

/// `reason` is one of the words of `docs/openapi.json`.
pub type LeftOut {
  LeftOut(path: String, reason: String)
}

/// A remote MCP server that a package names. Nothing of it is connected.
pub type Server {
  Server(name: String, url: String, transport: String)
}

/// Why nothing of a package is imported.
pub type PackageRefusal {
  /// A path that leaves the package.
  Escape(path: String)
  /// A path too long, or with characters that are not seen.
  UnreadablePath
  /// Two entries with one path.
  SameFile(path: String)
  TooManySkills(limit: Int)
  /// Neither a skill nor a remote MCP server.
  NothingToImport(left_out: List(LeftOut))
}

/// Where a package came from. `sha256` is of the archive as it was received.
pub type Source {
  Source(
    kind: SourceKind,
    url: String,
    commit: String,
    path: String,
    sha256: String,
  )
}

pub type SourceKind {
  Git
  Archive
}

/// A draft that an import made.
pub type Drafted {
  Drafted(name: String, version: Int, sha256: String)
}

/// One stored import, with what it made and what it left out.
pub type Imported {
  Imported(
    id: String,
    scope: String,
    source: Source,
    skills: List(Drafted),
    left_out: List(LeftOut),
    servers: List(Server),
    imported_by: String,
    imported_at: Timestamp,
  )
}

/// The same entry without its first directory; an entry at the top has none.
pub fn below_top(entry: Entry) -> Option(Entry) {
  case string.split_once(entry.path, "/") {
    Ok(#(_, "")) | Error(_) -> None
    Ok(#(_, below)) -> Some(Entry(..entry, path: below))
  }
}
