//// Local paths only. Check each component before descending, never resolve links.

import gleam/bit_array
import gleam/bool
import gleam/int
import gleam/list
import gleam/result
import gleam/string
import simplifile as fs

pub type Failure {
  Unsafe(path: String)
  TooLarge(path: String)
  Changed(path: String)
  Disk(path: String, why: fs.FileError)
}

pub fn describe(why: Failure) -> String {
  case why {
    Unsafe(path) -> "Unsafe path or file type: " <> path
    TooLarge(path) -> "Local limit exceeded: " <> path
    Changed(path) -> "Changed while reading: " <> path
    Disk(path, error) -> path <> ": " <> fs.describe_error(error)
  }
}

pub fn component(name: String) -> Bool {
  case name {
    "" | "." | ".." -> False
    _ ->
      string.lowercase(name) != ".git"
      && !string.contains(name, "\\")
      && !string.contains(name, "\u{0000}")
  }
}

pub fn directory(path: String) -> Result(fs.FileInfo, Failure) {
  use info <- result.try(fs.link_info(path) |> result.map_error(Disk(path, _)))
  case fs.file_info_type(info) {
    fs.Directory -> Ok(info)
    _ -> Error(Unsafe(path))
  }
}

pub fn root(path: String) -> Result(fs.FileInfo, Failure) {
  case path {
    "/" <> relative -> {
      use <- bool.guard(
        string.code_unit_size(path) > 4096,
        Error(TooLarge(path)),
      )
      let parts = string.split(relative, "/")
      use <- bool.guard(!list.all(parts, component), Error(Unsafe(path)))
      directories("", parts)
    }
    _ -> Error(Unsafe(path))
  }
}

fn directories(
  parent: String,
  parts: List(String),
) -> Result(fs.FileInfo, Failure) {
  case parts {
    [] -> Error(Unsafe(parent))
    [last] -> directory(parent <> "/" <> last)
    [first, ..rest] -> {
      let here = parent <> "/" <> first
      use _ <- result.try(directory(here))
      directories(here, rest)
    }
  }
}

/// Check the whole path, including ancestors outside the project. Do not
/// accept an alias of a project executable via a link or a dot segment.
pub fn trusted_program(workspace: String, path: String) -> Bool {
  case list.reverse(string.split(path, "/")) {
    [name, ..parents] -> {
      let parent = string.join(list.reverse(parents), "/")
      let permitted =
        component(name) && !string.starts_with(path, workspace <> "/")
      use <- bool.guard(!permitted, False)
      case root(parent) {
        Error(_) -> False
        Ok(dir) ->
          case file(parent, name, dir.dev) {
            Error(_) -> False
            Ok(info) ->
              int.bitwise_and(dir.mode, 0o022) == 0
              && int.bitwise_and(info.mode, 0o022) == 0
              && int.bitwise_and(info.mode, 0o111) != 0
          }
      }
    }
    [] -> False
  }
}

/// Relative to an already checked root. There is no expansion of user paths.
pub fn file(
  root: String,
  relative: String,
  device: Int,
) -> Result(fs.FileInfo, Failure) {
  use <- bool.guard(
    string.code_unit_size(relative) > 1024,
    Error(TooLarge(relative)),
  )
  let parts = string.split(relative, "/")
  use <- bool.guard(
    list.length(parts) > 32 || !list.all(parts, component),
    Error(Unsafe(relative)),
  )
  descend(root, parts, device)
}

fn descend(
  parent: String,
  parts: List(String),
  device: Int,
) -> Result(fs.FileInfo, Failure) {
  case parts {
    [] -> Error(Unsafe(parent))
    [name, ..rest] -> {
      let path = parent <> "/" <> name
      use info <- result.try(
        fs.link_info(path) |> result.map_error(Disk(path, _)),
      )
      use <- bool.guard(info.dev != device, Error(Unsafe(path)))
      case fs.file_info_type(info), rest {
        fs.Directory, [_, ..] -> descend(path, rest, device)
        fs.File, [] if info.nlinks == 1 -> Ok(info)
        _, _ -> Error(Unsafe(path))
      }
    }
  }
}

pub fn bytes(
  path: String,
  info: fs.FileInfo,
  limit: Int,
) -> Result(BitArray, Failure) {
  use <- bool.guard(
    fs.file_info_type(info) != fs.File || info.nlinks != 1,
    Error(Unsafe(path)),
  )
  use <- bool.guard(info.size > limit, Error(TooLarge(path)))
  use data <- result.try(fs.read_bits(path) |> result.map_error(Disk(path, _)))
  use after <- result.try(fs.link_info(path) |> result.map_error(Disk(path, _)))
  case
    bit_array.byte_size(data) == info.size
    && fs.FileInfo(..after, atime_seconds: info.atime_seconds) == info
  {
    True -> Ok(data)
    False -> Error(Changed(path))
  }
}
