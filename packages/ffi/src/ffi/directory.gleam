//// Unlike list_dir, list_dir_all returns undecodable names as raw binaries.

import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode
import gleam/erlang/atom.{type Atom}
import gleam/list
import gleam/result

pub type Failure {
  Unreadable(reason: Atom)
  NotUtf8
}

pub fn names(path: String) -> Result(List(String), Failure) {
  // With Latin-1 filename translation even arbitrary bytes become codepoints.
  case atom.to_string(native_encoding()) {
    "utf8" -> {
      use entries <- result.try(
        list_dir_all(path) |> result.map_error(Unreadable),
      )
      use entry <- list.try_map(entries)
      // Conversion returns an error or incomplete tuple for invalid bytes.
      characters_to_binary(entry)
      |> decode.run(decode.string)
      |> result.replace_error(NotUtf8)
    }
    _ -> Error(NotUtf8)
  }
}

@external(erlang, "file", "native_name_encoding")
fn native_encoding() -> Atom

@external(erlang, "file", "list_dir_all")
fn list_dir_all(path: String) -> Result(List(Dynamic), Atom)

@external(erlang, "unicode", "characters_to_binary")
fn characters_to_binary(name: Dynamic) -> Dynamic
