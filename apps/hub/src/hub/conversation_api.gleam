//// What a person does in a conversation, the same with their own agent and with
//// the agent of a team.

import gleam/http.{type Method, Delete, Get, Post, Put}
import gleam/option.{None, Some}
import hub/access
import hub/approval_api
import hub/context.{type Context}
import hub/conversation_list_api
import hub/conversation_queue
import hub/conversation_settings
import hub/erase_api
import hub/file_api
import hub/question_api
import hub/reply
import hub/session_api
import people.{type Person}
import sessions
import wisp.{type Request, type Response}

/// Whose agent a conversation is with.
pub type Agent {
  Personal
  Team(name: String)
}

/// The values start with the name of the conversation.
pub type Operation =
  fn(Request, Context, Person, Agent, List(String)) -> Response

/// What a program with a key may do with an operation, always in
/// a conversation of its key.
pub type Reach {
  /// The agent waits for a word of a person, and a program has none to give.
  PersonOnly
  /// It works with a conversation that is there.
  InPlace
  /// It may open the conversation.
  Opening
}

/// Only the person whose list it is may change it.
pub fn list_changes() -> List(#(Method, List(String), Operation)) {
  [#(Delete, [], remove_session), #(Put, ["title"], rename_session)]
}

/// Each with its path below the conversation.
pub fn operations() -> List(#(Method, List(String), Reach, Operation)) {
  let card = ["turns", "{turn_id}", "approvals", "{id}"]
  let question = ["turns", "{turn_id}", "questions", "{id}"]
  let file = ["files", "{id}"]
  [
    #(Get, [], InPlace, read_session),
    #(Delete, ["content"], PersonOnly, erase_content),
    #(Post, ["messages"], Opening, send_message),
    #(
      Delete,
      ["messages", "{sequence}"],
      InPlace,
      of_session(conversation_queue.cancel),
    ),
    #(Put, ["queue"], InPlace, change(conversation_queue.reorder)),
    #(Put, ["settings"], InPlace, change(conversation_settings.change)),
    #(Post, ["turns", "{turn_id}", "stop"], InPlace, stop_turn),
    #(Post, card, PersonOnly, answer_card),
    #(Post, question, PersonOnly, answer_question),
    #(Post, ["files"], Opening, upload_file),
    #(Get, ["files"], InPlace, of_session(file_api.index)),
    #(Get, file, InPlace, of_session(file_api.download)),
    #(Delete, file, InPlace, of_session(file_api.remove)),
  ]
}

fn change(
  serve: fn(Request, Context, Person, String) -> Response,
) -> Operation {
  fn(request, context, person, agent, values) {
    use name <- only(values)
    use session_id <- found(context, person, agent, name)
    serve(request, context, person, session_id)
  }
}

fn send_message(
  request: Request,
  context: Context,
  person: Person,
  agent: Agent,
  values: List(String),
) -> Response {
  use name <- only(values)
  use session_id, sandbox_name <- opened(context, person, agent, name)
  session_api.accept_message(request, context, session_id, sandbox_name)
}

/// A file may come before the first message.
fn upload_file(
  request: Request,
  context: Context,
  person: Person,
  agent: Agent,
  values: List(String),
) -> Response {
  use name <- only(values)
  use session_id, _ <- opened(context, person, agent, name)
  file_api.upload(request, context, person, session_id)
}

fn read_session(
  _request: Request,
  context: Context,
  person: Person,
  agent: Agent,
  values: List(String),
) -> Response {
  case values {
    [name] -> {
      use session_id <- found(context, person, agent, name)
      session_api.read_session(context, session_id, name)
    }
    _ -> wisp.not_found()
  }
}

fn rename_session(
  request: Request,
  context: Context,
  person: Person,
  agent: Agent,
  values: List(String),
) -> Response {
  use name <- only(values)
  conversation_list_api.rename(request, context, person, found(
    context,
    person,
    agent,
    name,
    _,
  ))
}

fn remove_session(
  _request: Request,
  context: Context,
  person: Person,
  agent: Agent,
  values: List(String),
) -> Response {
  use name <- only(values)
  use session_id <- found(context, person, agent, name)
  conversation_list_api.remove(context, person, session_id)
}

fn erase_content(
  _request: Request,
  context: Context,
  person: Person,
  agent: Agent,
  values: List(String),
) -> Response {
  use name <- only(values)
  use session_id <- found(context, person, agent, name)
  erase_api.conversation(context, person, session_id)
}

pub fn stop_turn(
  _request: Request,
  context: Context,
  person: Person,
  agent: Agent,
  values: List(String),
) -> Response {
  case values {
    [name, turn_id] -> {
      use session_id <- found(context, person, agent, name)
      session_api.stop_turn(context, session_id, turn_id)
    }
    _ -> wisp.not_found()
  }
}

fn answer_card(
  request: Request,
  context: Context,
  person: Person,
  agent: Agent,
  values: List(String),
) -> Response {
  case values {
    [name, turn_id, id] -> {
      use session_id <- found(context, person, agent, name)
      approval_api.answer(
        request,
        context,
        approval_api.Answer(person.id, session_id, turn_id, id),
      )
    }
    _ -> wisp.not_found()
  }
}

fn answer_question(
  request: Request,
  context: Context,
  person: Person,
  agent: Agent,
  values: List(String),
) -> Response {
  case values {
    [name, turn_id, id] -> {
      use session_id <- found(context, person, agent, name)
      question_api.answer(
        request,
        context,
        question_api.Target(person.id, session_id, turn_id, id),
      )
    }
    _ -> wisp.not_found()
  }
}

/// The conversation, a new one if there was none, and the name of its sandbox.
/// A turn of a team gets a sandbox of its own, so without sandboxes nothing is
/// stored for it.
pub fn opened(
  context: Context,
  person: Person,
  agent: Agent,
  name: String,
  next: fn(String, String) -> Response,
) -> Response {
  case agent {
    Personal ->
      access.open_conversation(context, person, name, next(_, person.id))
    Team(team) -> {
      use <- access.require_member(context, person, team)
      case access.sandbox(context) {
        None -> reply.problem("no_sandbox", 409)
        Some(_) -> {
          let next = next(_, sessions.per_turn_sandbox)
          access.open_team_conversation(context, person, team, name, next)
        }
      }
    }
  }
}

/// The conversation that is there already.
pub fn found(
  context: Context,
  person: Person,
  agent: Agent,
  name: String,
  next: fn(String) -> Response,
) -> Response {
  case agent {
    Personal -> access.require_conversation(context, person, name, next)
    Team(team) ->
      access.require_team_conversation(context, person, team, name, next)
  }
}

/// `serve` gets the session and the rest of the values.
fn of_session(
  serve: fn(Context, Person, String, List(String)) -> Response,
) -> Operation {
  fn(_request, context, person, agent, values) {
    case values {
      [name, ..rest] -> {
        use session_id <- found(context, person, agent, name)
        serve(context, person, session_id, rest)
      }
      [] -> wisp.not_found()
    }
  }
}

fn only(values: List(String), next: fn(String) -> Response) -> Response {
  case values {
    [value] -> next(value)
    _ -> wisp.not_found()
  }
}
