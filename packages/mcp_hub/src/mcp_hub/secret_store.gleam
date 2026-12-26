//// A key that stays in the secret store of the company, not with us: where it
//// is, and why it cannot be read (ADR-0114).

import gleam/bool
import gleam/list
import gleam/string

pub type Failure {
  /// No answer, or the store says to try again, as a sealed one does.
  Away
  /// Trying again does not help. The words hold nothing that the store gave.
  Unfit(why: String)
}

/// The path of the HTTP API after `/v1/` and one field of the secret there.
pub type Place {
  Place(path: String, field: String)
}

const length_limit = 512

const path_characters =
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./"

/// `secret/data/crm#token`. Only the key-value engine of version 2, whose paths
/// have `data` after the name of the engine. No step up and no query.
pub fn place(text: String) -> Result(Place, Failure) {
  let wrong =
    Error(Unfit(
      "a place is the path of a key-value secret of version 2 and a field, "
      <> "as in secret/data/crm#token",
    ))
  use <- bool.guard(string.length(text) > length_limit, wrong)
  case string.split(text, "#") {
    [path, field] -> {
      let steps = string.split(path, "/")
      let sound =
        field != ""
        && list.all(string.to_graphemes(path), string.contains(
          path_characters,
          _,
        ))
        && !list.any(steps, list.contains(["", ".", ".."], _))
        && list.contains(list.drop(steps, 1), "data")
      case sound {
        True -> Ok(Place(path:, field:))
        False -> wrong
      }
    }
    _ -> wrong
  }
}
