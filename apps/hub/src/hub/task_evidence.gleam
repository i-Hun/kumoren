//// Only an exact first line reserves a team card for review with evidence.
//// The criteria and the evidence live in the body and attempt result as before.

import egress
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleam/uri
import task_assignments
import tasks

pub fn criteria(body: String) -> Option(String) {
  case body {
    "[evidence-required]" <> rest ->
      case rest {
        "" -> Some("")
        "\n" <> text | "\r\n" <> text -> Some(text)
        _ -> None
      }
    _ -> None
  }
}

pub fn required(body: String) -> Bool {
  option.is_some(criteria(body))
}

pub fn check_criteria(
  body: String,
  has_goal: Bool,
) -> Result(Nil, tasks.Refusal) {
  case criteria(body) {
    Some(text) if !has_goal ->
      case string.trim(text) {
        "" -> Error(tasks.Invalid("criterion"))
        _ -> Ok(Nil)
      }
    Some(_) | None -> Ok(Nil)
  }
}

/// Only an assignment to the agent under read or reversible needs review.
pub fn check_review(
  body: String,
  acceptance: task_assignments.Acceptance,
) -> Result(Nil, tasks.Refusal) {
  case required(body) && acceptance != task_assignments.needs_review {
    True -> Error(tasks.Invalid("evidence_review"))
    False -> Ok(Nil)
  }
}

pub const instruction =
  "Evidence required for human review. In your final answer include at least one standalone line with actual evidence: Test result: followed by the test output, Screenshot: https://... or Pull request: https://... Use a single HTTPS link with a domain name and no credentials."

pub fn present(text: String) -> Bool {
  string.split(text, "\n")
  |> list.any(fn(line) {
    case string.trim(line) {
      "Test result: " <> output -> string.trim(output) != ""
      "Screenshot: " <> url | "Pull request: " <> url ->
        attachment(string.trim(url))
      _ -> False
    }
  })
}

/// Check the address without resolving it or fetching anything.
fn attachment(url: String) -> Bool {
  case url, uri.parse(url) {
    "https://" <> _, Ok(uri.Uri(host: Some(host), userinfo: None, port:, ..)) -> {
      let valid_port = case port {
        None -> !string.starts_with(url, "https://" <> host <> ":")
        Some(number) -> number > 0 && number <= 65_535
      }
      let host = string.lowercase(host)
      valid_port && egress.names(host) == Ok([host]) && !hex_ending(host)
    }
    _, _ -> False
  }
}

/// DNS validation already rejects decimal endings. Browsers also treat a
/// final hexadecimal label as an IPv4 number, even `0x` alone.
fn hex_ending(host: String) -> Bool {
  case list.last(string.split(host, ".")) {
    Ok("0x" <> digits) ->
      list.all(string.to_graphemes(digits), string.contains(
        "0123456789abcdef",
        _,
      ))
    _ -> False
  }
}
