//// The built web interface (ADR-0036) under `/app`, from the origin of the hub.
//// Its content security policy allows the inline scripts of `index.html` by
//// their hashes and nothing else that is not a file of this origin.

import gleam/bit_array
import gleam/bytes_tree
import gleam/crypto
import gleam/http.{Get}
import gleam/http/response
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import simplifile
import wisp.{type Request, type Response}

/// The index is read once, so that it and the hashes of its scripts always fit.
pub type Ui {
  Ui(directory: String, index: String, policy: String)
}

/// Why a directory holds no interface.
pub type LoadError {
  NoDirectory
  IndexNotRead(path: String, reason: simplifile.FileError)
}

/// Vite puts a hash of the content into the name of every file here.
const assets = "_nuxt"

const name_characters =
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~@+"

/// `Error` when the directory holds no `index.html` that can be read.
pub fn load(directory: String) -> Result(Ui, LoadError) {
  // An empty value would read `/index.html`.
  case directory {
    "" -> Error(NoDirectory)
    _ -> {
      let path = directory <> "/index.html"
      simplifile.read(path)
      |> result.map_error(IndexNotRead(path, _))
      |> result.map(fn(index) { Ui(directory:, index:, policy: policy(index)) })
    }
  }
}

/// The interface is optional; a named directory has to hold one.
pub fn setting(directory: Option(String)) -> Result(Option(Ui), LoadError) {
  case directory {
    None -> Ok(None)
    Some(directory) -> load(directory) |> result.map(Some)
  }
}

/// Without a configured interface nothing is here. `path` follows `/app`.
pub fn handle(
  request: Request,
  ui: Option(Ui),
  path: List(String),
) -> Response {
  case ui {
    None -> wisp.not_found() |> protect(policy(""))
    Some(ui) -> route(request, ui, path) |> protect(ui.policy)
  }
}

fn protect(answer: Response, policy: String) -> Response {
  answer
  |> response.set_header("content-security-policy", policy)
  |> response.set_header("x-content-type-options", "nosniff")
  |> response.set_header("referrer-policy", "no-referrer")
}

fn route(request: Request, ui: Ui, path: List(String)) -> Response {
  use <- wisp.require_method(request, Get)
  case path {
    [] | ["index.html"] -> index(ui)
    [first, ..] ->
      case first == assets || has_extension(path) {
        True -> file(ui, path)
        // An address of the application: its router reads it in the browser.
        False -> index(ui)
      }
  }
}

fn has_extension(path: List(String)) -> Bool {
  list.last(path)
  |> result.map(string.contains(_, "."))
  |> result.unwrap(False)
}

fn index(ui: Ui) -> Response {
  body(ui.index, "text/html; charset=utf-8", "no-store")
}

/// The path is never decoded: a name with `%`, a backslash or a leading dot is
/// no name of a built file, so no address leads out of the directory.
fn file(ui: Ui, path: List(String)) -> Response {
  let found = case list.all(path, plain_name) {
    True ->
      simplifile.read_bits(ui.directory <> "/" <> string.join(path, "/"))
      |> result.replace_error(Nil)
    False -> Error(Nil)
  }
  case found {
    Error(Nil) ->
      wisp.not_found() |> response.set_header("cache-control", "no-store")
    Ok(content) -> {
      let cache = case path {
        [first, ..] if first == assets -> "public, max-age=31536000, immutable"
        _ -> "no-cache"
      }
      wisp.ok()
      |> response.set_header("content-type", content_type(path))
      |> response.set_header("cache-control", cache)
      |> response.set_body(wisp.Bytes(bytes_tree.from_bit_array(content)))
    }
  }
}

fn body(content: String, content_type: String, cache: String) -> Response {
  wisp.ok()
  |> response.set_header("content-type", content_type)
  |> response.set_header("cache-control", cache)
  |> wisp.string_body(content)
}

fn plain_name(name: String) -> Bool {
  !string.starts_with(name, ".")
  && string.to_graphemes(name)
  |> list.all(string.contains(name_characters, _))
}

fn content_type(path: List(String)) -> String {
  let extension =
    list.last(path)
    |> result.try(fn(name) { string.split(name, ".") |> list.last })
    |> result.unwrap("")
  case extension {
    "js" | "mjs" -> "text/javascript; charset=utf-8"
    "css" -> "text/css; charset=utf-8"
    "html" -> "text/html; charset=utf-8"
    "json" | "map" -> "application/json"
    "txt" -> "text/plain; charset=utf-8"
    "svg" -> "image/svg+xml"
    "png" -> "image/png"
    "jpg" | "jpeg" -> "image/jpeg"
    "webp" -> "image/webp"
    "ico" -> "image/x-icon"
    "woff" -> "font/woff"
    "woff2" -> "font/woff2"
    _ -> "application/octet-stream"
  }
}

fn policy(index: String) -> String {
  let scripts =
    ["'self'", ..list.map(inline_scripts(index), source_hash)]
    |> string.join(" ")
  "default-src 'none'; script-src "
  <> scripts
  <> "; style-src 'self'; img-src 'self' data:; media-src blob:; "
  <> "font-src 'self'; "
  <> "connect-src 'self'; base-uri 'none'; form-action 'self'; "
  <> "frame-ancestors 'none'"
}

fn source_hash(script: String) -> String {
  let digest = crypto.hash(crypto.Sha256, bit_array.from_string(script))
  "'sha256-" <> bit_array.base64_encode(digest, True) <> "'"
}

/// The text of every `<script>` that the browser would run from the page itself.
/// A tag as Nuxt writes it has no `>` inside an attribute.
fn inline_scripts(html: String) -> List(String) {
  // A browser reads CRLF as LF before it hashes.
  string.replace(html, "\r\n", "\n")
  |> string.split("<script")
  |> list.drop(1)
  |> list.filter_map(fn(part) {
    use #(attributes, rest) <- result.try(string.split_once(part, ">"))
    use #(script, _) <- result.try(string.split_once(rest, "</script>"))
    case runs_inline(attributes) {
      True -> Ok(script)
      False -> Error(Nil)
    }
  })
}

/// Not a file of its own, and not data.
fn runs_inline(attributes: String) -> Bool {
  let has_source = string.contains(attributes <> " ", " src=")
  let is_script = case string.split_once(attributes, "type=\"") {
    Error(Nil) -> True
    Ok(#(_, rest)) ->
      list.any(["module\"", "text/javascript\"", "importmap\""], fn(kind) {
        string.starts_with(rest, kind)
      })
  }
  !has_source && is_script
}
