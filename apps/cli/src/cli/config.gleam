//// Where the client keeps its sign-in, and what the environment says.

import cli/hub.{type Hub, Hub}
import envoy
import gleam/dynamic/decode
import gleam/json
import gleam/option.{type Option}
import gleam/result
import gleam/string
import simplifile

/// Only the invoking user's environment can name a local hook.
pub fn send_hook() -> Option(String) {
  envoy.get("KUMONREN_SEND_HOOK") |> option.from_result
}

/// Why there is no hub to talk to.
pub type Missing {
  NeverSignedIn
  /// The file is there and cannot be used.
  Unusable(path: String)
  /// Neither `HOME` nor another setting says where the file is.
  NoHome
  NotKept(path: String, why: simplifile.FileError)
}

/// `KUMONREN_URL` with `KUMONREN_TOKEN` (the local token or a key) needs no file.
pub fn load() -> Result(Hub, Missing) {
  case envoy.get("KUMONREN_URL"), envoy.get("KUMONREN_TOKEN") {
    Ok(url), Ok(token) if url != "" && token != "" ->
      Ok(Hub(without_slash(url), hub.Bearer(token)))
    _, _ -> {
      use path <- result.try(path())
      case simplifile.read(path) {
        Ok(text) ->
          json.parse(text, saved()) |> result.replace_error(Unusable(path))
        Error(simplifile.Enoent) -> Error(NeverSignedIn)
        Error(_) -> Error(Unusable(path))
      }
    }
  }
}

pub fn without_slash(url: String) -> String {
  case string.ends_with(url, "/") {
    True -> without_slash(string.drop_end(url, 1))
    False -> url
  }
}

/// Only the person may read the file, from its first byte on.
pub fn save(hub: Hub) -> Result(String, Missing) {
  use path <- result.try(path())
  let fields = case hub.auth {
    hub.Bearer(token) -> [#("token", json.string(token))]
    hub.Session(cookie, form_key) -> [
      #("cookie", json.string(cookie)),
      #("form_key", json.string(form_key)),
    ]
    hub.Nobody -> []
  }
  let text =
    json.to_string(json.object([#("url", json.string(hub.url)), ..fields]))
  let written = {
    use Nil <- result.try(simplifile.create_directory_all(directory(path)))
    use Nil <- result.try(simplifile.write(path, ""))
    use Nil <- result.try(simplifile.set_permissions_octal(path, 0o600))
    simplifile.write(path, text)
  }
  case written {
    Ok(Nil) -> Ok(path)
    Error(why) -> Error(NotKept(path, why))
  }
}

pub fn forget() -> Result(Nil, Missing) {
  use path <- result.try(path())
  case simplifile.delete(path) {
    Ok(Nil) | Error(simplifile.Enoent) -> Ok(Nil)
    Error(why) -> Error(NotKept(path, why))
  }
}

fn path() -> Result(String, Missing) {
  case
    envoy.get("KUMONREN_CONFIG"),
    envoy.get("XDG_CONFIG_HOME"),
    envoy.get("HOME")
  {
    Ok(path), _, _ if path != "" -> Ok(path)
    _, Ok(base), _ if base != "" -> Ok(base <> "/kumonren/client.json")
    _, _, Ok(home) if home != "" -> Ok(home <> "/.config/kumonren/client.json")
    _, _, _ -> Error(NoHome)
  }
}

fn directory(path: String) -> String {
  case string.split(path, "/") |> without_last {
    [] -> "."
    parts -> string.join(parts, "/")
  }
}

fn without_last(parts: List(String)) -> List(String) {
  case parts {
    [] | [_] -> []
    [first, ..rest] -> [first, ..without_last(rest)]
  }
}

fn saved() -> decode.Decoder(Hub) {
  use url <- decode.field("url", decode.string)
  let token = {
    use token <- decode.field("token", decode.string)
    decode.success(hub.Bearer(token))
  }
  let session = {
    use cookie <- decode.field("cookie", decode.string)
    use form_key <- decode.field("form_key", decode.string)
    decode.success(hub.Session(cookie, form_key))
  }
  use auth <- decode.then(decode.one_of(token, [session]))
  decode.success(Hub(url, auth))
}
