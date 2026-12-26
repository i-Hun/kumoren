//// The arguments of one run. Pure.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

/// A conversation: with the own agent, or with the agent of a team.
pub type Place {
  Place(team: Option(String), name: String)
}

pub type Output {
  Text
  Json
}

pub type Follow {
  /// Show the answer as it comes, until the turn ends or waits.
  Follow
  NoWait
}

/// What a person signs in with.
pub type With {
  /// What the hub asks for: a code from the browser, or the local token.
  OwnSignIn
  /// A key for programs.
  Key
}

pub type Decision {
  Approve
  Deny
}

pub type Command {
  Help
  Login(url: String, with: With)
  Logout
  Snapshot(root: String)
  Rollback(root: String, id: String)
  Send(
    place: Place,
    text: String,
    project: Option(String),
    request_key: Option(String),
    model: Option(String),
    follow: Follow,
    output: Output,
  )
  /// Serve an editor over the Agent Client Protocol.
  Acp(team: Option(String), model: Option(String))
  Watch(place: Place, output: Output)
  Show(place: Place, output: Output)
  /// One page of the person's conversations. `None`: the first one.
  Conversations(cursor: Option(String), output: Output)
  Stop(place: Place, output: Output)
  Decide(
    place: Place,
    card: String,
    digest: String,
    decision: Decision,
    output: Output,
  )
  Answer(place: Place, question: String, answer: String, output: Output)
  Spend(output: Output)
}

/// Why the arguments say nothing.
pub type Misuse {
  UnknownCommand(String)
  UnknownOption(String)
  MissingValue(option: String)
  WrongArguments(command: String)
  WrongName(String)
}

type Options {
  Options(
    team: Option(String),
    project: Option(String),
    request_key: Option(String),
    cursor: Option(String),
    model: Option(String),
    follow: Follow,
    output: Output,
    with: With,
  )
}

/// Options may stand anywhere; after `--` everything is an argument.
pub fn parse(arguments: List(String)) -> Result(Command, Misuse) {
  let start = Options(None, None, None, None, None, Follow, Text, OwnSignIn)
  use #(words, options) <- result.try(split(arguments, [], start))
  case words {
    [] | ["help"] -> Ok(Help)
    [name, ..rest] -> command(name, rest, options)
  }
}

fn split(
  arguments: List(String),
  words: List(String),
  options: Options,
) -> Result(#(List(String), Options), Misuse) {
  case arguments {
    [] -> Ok(#(list.reverse(words), options))
    ["--", ..rest] -> Ok(#(list.append(list.reverse(words), rest), options))
    ["--help", ..] -> Ok(#(["help"], options))
    ["--json", ..rest] -> split(rest, words, Options(..options, output: Json))
    ["--no-wait", ..rest] ->
      split(rest, words, Options(..options, follow: NoWait))
    ["--key", ..rest] -> split(rest, words, Options(..options, with: Key))
    ["--project", value, ..rest] ->
      split(rest, words, Options(..options, project: Some(value)))
    ["--model", value, ..rest] ->
      split(rest, words, Options(..options, model: Some(value)))
    ["--team", value, ..rest] ->
      split(rest, words, Options(..options, team: Some(value)))
    ["--idempotency-key", value, ..rest] ->
      split(rest, words, Options(..options, request_key: Some(value)))
    ["--cursor", value, ..rest] ->
      split(rest, words, Options(..options, cursor: Some(value)))
    ["--team" as option]
    | ["--project" as option]
    | ["--model" as option]
    | ["--idempotency-key" as option]
    | ["--cursor" as option] -> Error(MissingValue(option))
    [word, ..rest] ->
      case string.starts_with(word, "--") {
        True -> Error(UnknownOption(word))
        False -> split(rest, [word, ..words], options)
      }
  }
}

fn command(
  name: String,
  rest: List(String),
  options: Options,
) -> Result(Command, Misuse) {
  let Options(
    team:,
    project:,
    request_key:,
    cursor:,
    model:,
    follow:,
    output:,
    with:,
  ) = options
  let place = fn(conversation, next: fn(Place) -> Command) {
    use conversation <- result.try(valid(conversation))
    use team <- result.map(case team {
      Some(team) -> valid(team) |> result.map(Some)
      None -> Ok(None)
    })
    next(Place(team, conversation))
  }
  case name, rest {
    "login", [url] -> Ok(Login(url, with))
    "logout", [] -> Ok(Logout)
    "snapshot", [root] -> Ok(Snapshot(root))
    "rollback", [root, id] -> Ok(Rollback(root, id))
    "list", [] -> Ok(Conversations(cursor, output))
    "send", [conversation, first, ..more] -> {
      let text = string.join([first, ..more], " ")
      use place <- place(conversation)
      Send(place, text, project, request_key, model, follow, output)
    }
    "follow", [conversation] -> place(conversation, Watch(_, output))
    "show", [conversation] -> place(conversation, Show(_, output))
    "stop", [conversation] -> place(conversation, Stop(_, output))
    "approve", [conversation, card, digest] ->
      place(conversation, Decide(_, card, digest, Approve, output))
    "deny", [conversation, card, digest] ->
      place(conversation, Decide(_, card, digest, Deny, output))
    "answer", [conversation, question, first, ..more] -> {
      let answer = string.join([first, ..more], " ")
      use place <- place(conversation)
      Answer(place, question, answer, output)
    }
    "spend", [] -> Ok(Spend(output))
    "acp", [] ->
      case team {
        Some(team) -> valid(team) |> result.map(fn(t) { Acp(Some(t), model) })
        None -> Ok(Acp(None, model))
      }
    "help", _
    | "login", _
    | "logout", _
    | "snapshot", _
    | "rollback", _
    | "list", _
    | "send", _
    | "follow", _
    | "show", _
    | "stop", _
    | "approve", _
    | "deny", _
    | "answer", _
    | "spend", _
    | "acp", _
    -> Error(WrongArguments(name))
    _, _ -> Error(UnknownCommand(name))
  }
}

/// The names that the API takes, so that none needs quoting in a shell.
fn valid(name: String) -> Result(String, Misuse) {
  let allowed =
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"
  let fits =
    name != ""
    && string.length(name) <= 64
    && list.all(string.to_graphemes(name), string.contains(allowed, _))
  case fits {
    True -> Ok(name)
    False -> Error(WrongName(name))
  }
}
