//// What a trigger is and when it starts next. Pure.
////
//// A wall time is what a clock of a zone shows, written as seconds since 1970 of
//// that clock. An instant is seconds since 1970 in UTC.

import gleam/bool
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

pub const name_limit = 100

/// Leaves room in a message for the line that says which trigger sent it.
pub const prompt_limit = 16_000

/// Characters of a script.
pub const script_limit = 4000

/// How many a person has at once.
pub const per_person = 100

const expression_limit = 100

const field_limit = 200

/// How many values a filter of events may have, and the characters of each.
const values_limit = 20

const value_limit = 100

/// Times that the clock of a zone skips. A change of the clock hides at most a
/// day of minutes.
const skipped_limit = 1500

pub type Plan {
  Once(at: Int)
  /// Five fields of cron, or a word such as `@daily`, on the clock of an IANA
  /// zone. A day of the month and a day of the week that are both given must
  /// both match.
  Cron(expression: String, zone: String)
  /// Each time another program sends an event that passes this check, and, if
  /// `only` is given, that it narrows to.
  Event(check: Check, only: Option(Only))
}

/// How a program shows that an event is its own. Header names are lower case.
pub type Check {
  /// The signature of Standard Webhooks, over the id, the time and the body.
  Standard
  /// The HMAC-SHA256 of the body in hex in this header, with or without
  /// `sha256=` before it.
  Signed(header: String)
  /// The secret itself in this header.
  Token(header: String)
}

/// Where the result of a run goes besides its conversation.
pub type Report {
  /// Nowhere else.
  Kept
  /// To the chat of the person.
  Chat
  /// To the chat, unless the agent says that there is nothing to report.
  ChatIfNews
}

/// The word that the store and the API hold.
pub fn report_name(report: Report) -> String {
  case report {
    Kept -> "kept"
    Chat -> "chat"
    ChatIfNews -> "chat_if_news"
  }
}

/// No report has this name.
pub type UnknownReport {
  UnknownReport
}

pub fn report_named(name: String) -> Result(Report, UnknownReport) {
  case name {
    "kept" -> Ok(Kept)
    "chat" -> Ok(Chat)
    "chat_if_news" -> Ok(ChatIfNews)
    _ -> Error(UnknownReport)
  }
}

/// Which events start a run: those whose JSON body has one of these values in
/// this field. The field is named by the keys that lead to it, with dots, such
/// as `object_attributes.action`.
pub type Only {
  Only(field: String, values: List(String))
}

/// What a person asks for.
pub type Draft {
  Draft(
    /// A team of theirs, whose agent does the work; none: their own agent.
    team: Option(String),
    name: String,
    /// The message of each run.
    prompt: String,
    /// A conversation that is there already and hears each run; none: each run
    /// begins a new one.
    conversation: Option(String),
    plan: Plan,
    /// A command that runs before the model. The model is called only when it
    /// does not end with 0.
    script: Option(String),
    report: Report,
  )
}

/// The next start: its instant, and the time on the wall clock that it is for.
pub type Start {
  Start(at: Int, wall: Int)
}

pub type Invalid {
  InvalidName
  InvalidPrompt
  InvalidExpression
  UnknownZone
  /// A single time that has passed, or an expression that never matches.
  NeverStarts
  InvalidHeader
  InvalidScript
  InvalidFilter
}

/// The expression gives no next time, or cannot be read.
pub type NoMatch {
  NoMatch
}

/// The clocks and the cron expressions. `Error` of `wall` and `instant` is a
/// failure of the store that knows the zones.
pub type Calendar(failure) {
  Calendar(
    /// The first wall time after this one that the expression matches.
    next: fn(String, Int) -> Result(Int, NoMatch),
    /// What the clock of the zone shows at an instant.
    wall: fn(Int, String) -> Result(Int, failure),
    /// When the clock of the zone shows this wall time.
    instant: fn(Int, String) -> Result(Int, failure),
    known: fn(String) -> Result(Bool, failure),
  )
}

pub type Unplanned(failure) {
  Refused(Invalid)
  ClockFailed(failure)
}

/// The draft with its name trimmed, or the first thing that is wrong with it.
pub fn checked(draft: Draft) -> Result(Draft, Invalid) {
  let name = string.trim(draft.name)
  let one_line = !string.contains(name, "\n") && !string.contains(name, "\r")
  use <- bool.guard(
    name == "" || string.length(name) > name_limit || !one_line,
    Error(InvalidName),
  )
  use <- bool.guard(
    string.trim(draft.prompt) == ""
      || string.length(draft.prompt) > prompt_limit
      || string.contains(draft.prompt, "\u{0}"),
    Error(InvalidPrompt),
  )
  let script = option.unwrap(draft.script, "-")
  use <- bool.guard(
    string.trim(script) == ""
      || string.length(script) > script_limit
      || string.contains(script, "\u{0}"),
    Error(InvalidScript),
  )
  case draft.plan {
    Cron(expression:, ..) ->
      case string.length(expression) > expression_limit {
        True -> Error(InvalidExpression)
        False -> Ok(Draft(..draft, name:))
      }
    Once(_) -> Ok(Draft(..draft, name:))
    Event(check:, only:) -> {
      use <- bool.guard(
        !option.unwrap(option.map(only, is_filter), True),
        Error(InvalidFilter),
      )
      case check {
        Standard -> Ok(Draft(..draft, name:))
        Signed(header:) | Token(header:) ->
          case is_header(header) {
            True -> Ok(Draft(..draft, name:))
            False -> Error(InvalidHeader)
          }
      }
    }
  }
}

fn is_filter(only: Only) -> Bool {
  let short = fn(text, limit) {
    string.length(text) <= limit && !string.contains(text, "\u{0}")
  }
  let count = list.length(only.values)
  short(only.field, field_limit)
  && !list.contains(string.split(only.field, "."), "")
  && count > 0
  && count <= values_limit
  && list.all(only.values, fn(value) {
    value != "" && short(value, value_limit)
  })
}

/// A lower-case name, as the server gives the headers of a request.
fn is_header(name: String) -> Bool {
  let letters = "abcdefghijklmnopqrstuvwxyz0123456789-_"
  name != ""
  && string.length(name) <= 100
  && list.all(string.to_graphemes(name), string.contains(letters, _))
}

/// The first start after `after`, none for a trigger that waits for events. A
/// single time starts only if it is still to come.
pub fn first(
  calendar: Calendar(failure),
  plan: Plan,
  after after: Int,
) -> Result(Option(Start), Unplanned(failure)) {
  case plan {
    Event(..) -> Ok(None)
    Once(at:) ->
      case at > after {
        True -> Ok(Some(Start(at:, wall: at)))
        False -> Error(Refused(NeverStarts))
      }
    Cron(expression:, zone:) -> {
      use known <- result.try(
        calendar.known(zone) |> result.map_error(ClockFailed),
      )
      use <- bool.guard(!known, Error(Refused(UnknownZone)))
      following(calendar, expression, zone, after) |> result.map(Some)
    }
  }
}

/// The first wall time of the expression whose instant is after `after`. A time
/// that the clock of the zone skips starts when the clock has jumped over it,
/// and a time that comes twice starts once.
pub fn following(
  calendar: Calendar(failure),
  expression: String,
  zone: String,
  after: Int,
) -> Result(Start, Unplanned(failure)) {
  use wall <- result.try(
    calendar.wall(after, zone) |> result.map_error(ClockFailed),
  )
  seek(calendar, expression, zone, after, wall, skipped_limit)
}

fn seek(
  calendar: Calendar(failure),
  expression: String,
  zone: String,
  after: Int,
  from: Int,
  tries: Int,
) -> Result(Start, Unplanned(failure)) {
  use wall <- result.try(
    calendar.next(expression, from)
    |> result.replace_error(Refused(InvalidExpression)),
  )
  use at <- result.try(
    calendar.instant(wall, zone) |> result.map_error(ClockFailed),
  )
  case at > after, tries {
    True, _ -> Ok(Start(at:, wall:))
    False, 0 -> Error(Refused(NeverStarts))
    False, _ -> seek(calendar, expression, zone, after, wall, tries - 1)
  }
}

/// Only for a plan that comes again: none after a single time.
pub fn after_run(
  calendar: Calendar(failure),
  plan: Plan,
  now: Int,
) -> Result(Option(Start), Unplanned(failure)) {
  case plan {
    Once(_) | Event(..) -> Ok(None)
    Cron(expression:, zone:) ->
      following(calendar, expression, zone, now) |> result.map(Some)
  }
}
