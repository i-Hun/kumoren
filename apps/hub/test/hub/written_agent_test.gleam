//// An agent that people wrote answers in a conversation, through the router on
//// PostgreSQL: who may choose it, which version answers and what it can use.

import audit
import gleam/dict
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import hub/agent_powers
import hub/agent_support
import hub/context.{type Context, Context}
import hub/mcp/tools_api
import hub/mcp/tools_support.{Works}
import hub/media
import hub/send
import hub/send_support
import hub/skill_support
import hub/split_task
import hub/support.{type Turn}
import hub/written_agent
import identity
import model_media
import sessions
import skill_hub

const servers = ["find_tools", "describe_tool", "call_tool", "call_tools"]

fn tools(claim: String) -> List(String) {
  let assert Ok(tools) =
    json.parse(claim, decode.at(["tools"], decode.list(decode.string)))
  tools
}

fn instructions(claim: String) -> String {
  let assert Ok(text) =
    json.parse(claim, decode.at(["agent", "instructions"], decode.string))
  text
}

fn end(context: Context, turn: Turn) -> Nil {
  let assert Ok(_) =
    sessions.fail_turn(
      context.turns,
      turn_id: turn.id,
      claim_number: 1,
      code: "over",
    )
  Nil
}

/// What the engine asks for with a tool of the hub.
fn ask(
  context: Context,
  turn: Turn,
  route: String,
  fields: List(#(String, String)),
) -> #(Int, String) {
  let body = list.map(fields, fn(field) { #(field.0, json.string(field.1)) })
  support.call(context, turn, turn.token, route, support.fresh("k"), body)
}

/// A place for the turns of one test, where no other turn waits.
fn with_sandboxes(context: Context) -> Context {
  support.drain(context)
  support.in_sandbox(context, support.fresh("sandbox"))
}

pub fn an_agent_has_only_what_it_names_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let name = support.fresh("a")
  let skill = support.fresh("s")
  let other = support.fresh("s")
  list.each([skill, other], fn(name) {
    skill_support.published_by_others(hub.db, "company", name)
  })
  let named =
    "tools: [" <> hub.server <> "/find]\nskills: [company/" <> skill <> "]\n"
  agent_support.publish(hub.db, "company", name, 1, named, "Find the customer.")
  let context = with_sandboxes(hub.context)
  let hub = tools_support.Hub(..hub, context:)
  let session = support.fresh("s")
  let #(turn, claim) = agent_support.asked(context, session, "company/" <> name)
  assert instructions(claim) == "Find the customer."
  assert tools(claim) == servers
  assert string.contains(claim, "\"sandbox\":null")

  let look = fn(tool, field, text) {
    let text = json.to_string(json.string(text))
    send_support.content(
      tools_support.ask(hub, turn, "q", tool, [#(field, text)]),
    )
  }
  let found = look("find_tools", "text", "customer")
  assert string.contains(found, hub.server <> "/find")
  assert !string.contains(found, hub.server <> "/drop")
  assert string.contains(
    look("describe_tool", "tool", hub.server <> "/drop"),
    "no such tool",
  )
  let call = fn(id, tool) {
    send_support.content(tools_support.call(hub, turn, id, tool, "{}"))
  }
  assert string.contains(call("c1", "drop"), "not sent: there is no such tool")
  let assert #(200, listed) =
    support.call(context, turn, turn.token, "send", "call", [
      #("call_id", json.string("c4")),
      #("tool", json.string("call_tools")),
      #(
        "arguments",
        json.string("{\"tool\":\"" <> hub.server <> "/drop\",\"arguments\":{}}"),
      ),
    ])
  assert string.contains(listed, "/drop: there is no such tool")
  assert tools_support.sends(hub) == 0
  assert call("c2", "find") == "worked"
  assert send_support.send(context, turn, "c3", send_support.arguments).0 == 403

  let assert #(200, skills) =
    ask(context, turn, "skills", [#("action", "list")])
  assert string.contains(skills, skill)
  assert !string.contains(skills, other)
  let read = fn(name) {
    ask(context, turn, "skills", [
      #("action", "read"),
      #("scope", "company"),
      #("name", name),
    ]).0
  }
  assert read(skill) == 200
  assert read(other) == 404
  assert ask(context, turn, "tasks", [#("action", "list")]).0 == 403
  assert ask(context, turn, "files", [#("action", "list")]).0 == 403
}

pub fn an_agent_that_names_the_tools_of_the_hub_has_them_test() -> Nil {
  use hub <- tools_support.hub(Works)
  let name = support.fresh("a")
  let named = "tools: [send, sandbox]\n"
  agent_support.publish(hub.db, "company", name, 1, named, "Tell them.")
  let context = with_sandboxes(hub.context)
  let #(turn, claim) =
    agent_support.asked(context, support.fresh("s"), "company/" <> name)
  assert tools(claim) == ["sandbox", "send"]
  assert string.contains(claim, support.launcher_url)
  assert send_support.send(context, turn, "c1", send_support.arguments)
    == send_support.waiting
  // It names no tool of a server, so it cannot even look for one.
  let asks = [#("text", "\"a\"")]
  assert tools_support.ask(hub, turn, "q", "find_tools", asks).0 == 403
}

/// Whoever adds a tool to the hub decides whether an agent can name it.
pub fn an_agent_can_name_every_tool_of_the_hub_test() -> Nil {
  use hub <- tools_support.hub(Works)
  // Every tool that the operator can set up is set up here.
  let assert Ok(drawer) =
    model_media.drawer(
      model: "painter",
      price_version: "test-1",
      image_price: 1,
      send: fn(_) { Ok(<<>>) },
    )
  let installed =
    Context(
      ..hub.context,
      media: media.Media(..hub.context.media, drawer: Some(drawer)),
    )
  let others =
    list.filter(send.granted(installed, []), fn(tool) {
      !tools_api.is_ours(tool)
    })
  // A claim grants these two by the conversation, not by the installation.
  let by_claim = [agent_powers.sandbox, split_task.tool]
  assert list.sort(list.append(by_claim, others), string.compare)
    == list.sort(skill_hub.hub_tools, string.compare)
}

pub fn a_turn_keeps_its_version_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let name = support.fresh("a")
  let agent = "company/" <> name
  agent_support.publish(db, "company", name, 1, "", "First.")
  let session = support.fresh("s")
  let question = support.fresh("question")
  let assert #(202, _) = agent_support.say(context, session, question, agent)
  let #(turn, claim) = agent_support.claimed(context, question)
  assert instructions(claim) == "First."
  agent_support.publish(db, "company", name, 2, "", "Second.")
  let assert #(200, _) =
    support.call(context, turn, turn.token, "release", "release", [])
  // Another engine goes on with the same text.
  let #(again, claim) = agent_support.claimed(context, question)
  assert again.id == turn.id
  assert instructions(claim) == "First."
  let assert Ok(events) = audit.events(db, turn.id)
  let assert [chosen] =
    list.filter(events, fn(found) { found.event.kind == written_agent.kind })
  let fact = dict.get(chosen.event.facts, _)
  assert fact("scope") == Ok(audit.Code("company"))
  assert fact("name") == Ok(audit.Code(name))
  assert fact("version") == Ok(audit.Number(1))
  let assert Ok(_) =
    sessions.fail_turn(
      context.turns,
      turn_id: turn.id,
      claim_number: 2,
      code: "over",
    )

  // The next turn takes the version in use, and after a rollback the old one.
  let #(second, claim) = agent_support.asked(context, session, agent)
  assert instructions(claim) == "Second."
  end(context, second)
  agent_support.put_in_use(db, "company", name, 1, 2)
  let #(_, claim) = agent_support.asked(context, session, agent)
  assert instructions(claim) == "First."
}

pub fn an_agent_stays_in_its_conversation_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let name = support.fresh("a")
  let agent = "company/" <> name
  agent_support.publish(db, "company", name, 1, "", "Help.")
  agent_support.publish(db, "company", name <> "-2", 1, "", "Help.")
  let session = support.fresh("s")
  let #(turn, _) = agent_support.asked(context, session, agent)
  end(context, turn)
  let assert #(200, body) = support.read(context, session)
  assert support.text_of(body, "agent") == agent
  assert agent_support.say(context, session, "another", agent <> "-2")
    == #(409, "{\"error\":\"other_agent\"}")
  // A message without its name goes to it too.
  let question = support.fresh("question")
  let path = "/api/v1/sessions/" <> session <> "/messages"
  let assert #(202, _) =
    support.send(
      context,
      support.post(path, support.access_token, question, [
        #("text", json.string(question)),
      ]),
    )
  let #(_, claim) = agent_support.claimed(context, question)
  assert instructions(claim) == "Help."
}

pub fn a_message_that_is_not_accepted_chooses_nothing_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let name = support.fresh("a")
  let agent = "company/" <> name
  agent_support.publish(db, "company", name, 1, "", "Help.")
  let session = support.fresh("s")
  let chosen = fn() { written_agent.of_conversation(context, session) }
  let path = "/api/v1/sessions/" <> session <> "/messages"
  let say = fn(text, fields) {
    support.send(
      context,
      support.post(path, support.access_token, "r-1", [
        #("text", json.string(text)),
        ..fields
      ]),
    ).0
  }
  let with_agent = [#("agent", json.string(agent))]
  assert say("  ", with_agent) == 422
  assert chosen() == Ok(None)
  // The same message once more is the first one, whatever it names.
  assert say("hello", []) == 202
  assert say("hello", with_agent) == 202
  assert chosen() == Ok(None)
  assert agent_support.say(context, session, "again", agent).0 == 202
  assert chosen() == Ok(Some(agent))
}

/// A message finds that another one chose between its check and its write.
pub fn the_faster_of_two_choices_stays_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let name = support.fresh("a")
  agent_support.publish(db, "company", name, 1, "", "Help.")
  let session = support.fresh("s")
  let accept = context.accept_with_choice
  let slow =
    Context(..context, accept_with_choice: fn(id, key, text, sandbox, choose) {
      let assert Ok(True) =
        skill_hub.choose_agent(
          db,
          conversation: id,
          scope: "company",
          name: "faster",
        )
      accept(id, key, text, sandbox, choose)
    })
  let agent = "company/" <> name
  assert agent_support.say(slow, session, "hello", agent).0 == 503
  // The message is not stored either.
  assert support.read(context, session).0 == 404
  assert agent_support.say(context, session, "hello", agent).0 == 409
}

pub fn a_hub_that_compares_reports_has_no_other_agent_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let name = support.fresh("a")
  agent_support.publish(db, "company", name, 1, "", "Help.")
  let session = support.fresh("s")
  let comparing = support.comparing(context)
  assert agent_support.say(comparing, session, "hello", "company/" <> name).0
    == 404
  assert written_agent.of_conversation(context, session) == Ok(None)
}

pub fn a_turn_from_before_the_choice_goes_on_without_the_agent_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let name = support.fresh("a")
  agent_support.publish(db, "company", name, 1, "", "Help.")
  let session = support.fresh("s")
  let turn = support.claimed(context, session)
  let assert #(202, _) =
    agent_support.say(
      context,
      session,
      support.fresh("question"),
      "company/" <> name,
    )
  let assert #(200, _) =
    support.call(context, turn, turn.token, "release", "release", [])
  let #(again, claim) = agent_support.claimed(context, "Compare " <> session)
  assert again.id == turn.id
  assert string.contains(claim, "\"agent\":null")
}

pub fn nobody_talks_to_an_agent_that_they_may_not_use_test() -> Nil {
  use skills <- skill_support.with_skills
  let context = skills.context
  let name = support.fresh("a")
  agent_support.publish(context.db, skills.foreign, name, 1, "", "Help.")
  let unknown = #(404, "{\"error\":\"unknown_agent\"}")
  let try = fn(agent) {
    let session = support.fresh("s")
    let answer = agent_support.say(context, session, "hello", agent)
    let assert Ok(chosen) = written_agent.of_conversation(context, session)
    #(answer, chosen)
  }
  assert try(skills.foreign <> "/" <> name) == #(unknown, None)
  assert try("company/" <> name) == #(unknown, None)
  assert try(name) == #(unknown, None)
  assert try("") == #(unknown, None)
  // A skill is no agent.
  skill_support.published_by_others(context.db, "company", name)
  assert try("company/" <> name) == #(unknown, None)
}

/// The team lets the person use its agent and takes that back.
pub fn a_right_that_is_gone_ends_the_conversation_test() -> Nil {
  use skills <- skill_support.with_skills
  let context = skills.context
  support.drain(context)
  let name = support.fresh("a")
  agent_support.publish(context.db, skills.foreign, name, 1, "", "Help.")
  let share = fn(grant, seen) {
    let assert Ok(_) =
      skill_hub.change_access(
        skill_hub.postgres(context.db),
        scopes: [skills.foreign],
        scope: skills.foreign,
        name:,
        with: skill_support.mine,
        grant:,
        seen:,
        person: "other",
      )
    Nil
  }
  share(skill_hub.given, 0)
  let agent = skills.foreign <> "/" <> name
  let session = support.fresh("s")
  let #(turn, _) = agent_support.asked(context, session, agent)
  end(context, turn)
  let assert #(202, _) = agent_support.say(context, session, "more", agent)
  share(skill_hub.not_given, 1)
  assert support.claim(context, support.fresh("claim")) == #(204, "")
  assert support.states(context, session)
    == [sessions.Failed("over"), sessions.Failed("agent_not_available")]
}

/// In a conversation of a team its agent has the scopes of the team.
pub fn the_agent_of_a_person_answers_in_no_team_test() -> Nil {
  use skills <- skill_support.with_skills
  let context = support.with_sandboxes(skills.context)
  support.drain(context)
  let name = support.fresh("a")
  list.each([skill_support.mine, skills.team], fn(scope) {
    agent_support.publish(context.db, scope, name, 1, "", "Help.")
  })
  let assert "team/" <> team = skills.team
  let session = support.fresh("s")
  let path = "/api/v1/teams/" <> team <> "/sessions/" <> session <> "/messages"
  let question = support.fresh("question")
  let say = fn(scope) {
    support.send(
      context,
      support.post(path, support.access_token, question, [
        #("text", json.string(question)),
        #("agent", json.string(scope <> "/" <> name)),
      ]),
    ).0
  }
  assert say(skill_support.mine) == 404
  assert say(skills.team) == 202
  let #(_, claim) = agent_support.claimed(context, question)
  assert instructions(claim) == "Help."
}

pub fn a_token_without_a_known_agent_gets_nothing_test() -> Nil {
  use db <- support.with_database
  let context = support.hub(db, None)
  let turn = support.claimed(context, support.fresh("s"))
  let assert Ok(grant) =
    identity.verify_turn_token(
      context.turn_key,
      context.clock,
      token: turn.token,
      turn_id: turn.id,
    )
  assert written_agent.of(context, grant) == Ok(None)
  use version <- list.each(["company/nobody:1", "company/nobody", "nobody:1"])
  let grant = identity.Grant(..grant, written_agent: Some(version))
  assert written_agent.of(context, grant) == Error(written_agent.NotThere)
}
