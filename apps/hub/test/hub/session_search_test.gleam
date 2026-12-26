import gleam/http.{Get, Post}
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import gleam/time/timestamp
import hub/api_session_support as browser
import hub/company_people as company
import hub/context.{type Context}
import hub/conversation_list_support as conversations
import hub/openapi
import hub/support
import people.{type Person}
import rights
import session_erasure
import session_imports
import sessions
import wisp/simulate

fn exchange(
  ctx: Context,
  person: Person,
  team: Option(String),
  name: String,
  question: String,
  answer: String,
) -> #(String, String) {
  let fresh = support.fresh("id")
  let assert Ok(id) = case team, person == people.local_user {
    Some(team), _ -> ctx.conversations.open_team(person.id, team, name, fresh)
    None, False -> ctx.conversations.open(person.id, name, fresh)
    None, True -> Ok(name)
  }
  let assert Ok(_) =
    session_imports.exchange(
      ctx.db,
      session_id: id,
      id: support.fresh("exchange"),
      text: question,
      answer:,
      sandbox_name: "local",
      at: timestamp.system_time(),
    )
  let assert Ok([sessions.Entry(turn: Some(turn), ..)]) =
    sessions.read_session(ctx.turns, session_id: id)
  #(id, turn.turn_id)
}

fn search(ctx: Context, person: Person, query: String) -> String {
  let request =
    support.post("/api/v1/session-search", support.access_token, "search", [
      #("query", json.string(query)),
    ])
  let assert #(200, body) = case person == people.local_user {
    True -> support.send(ctx, request)
    False ->
      conversations.call(ctx, person, Post, "session-search", [], request)
  }
  body
}

pub fn the_local_user_finds_only_their_own_turn_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  let ann = company.someone(db, "Ann")
  let query = support.fresh("Query%_")
  let name = support.fresh("local")
  let #(_, turn) = exchange(ctx, people.local_user, None, name, query, "OK")
  let raced = {
    use <- conversations.after_owners(ctx)
    let _ = exchange(ctx, ann, None, support.fresh("private"), query, "OK")
    Nil
  }
  let body =
    search(raced, people.local_user, "  " <> string.lowercase(query) <> " ")
  let assert Some([hit]) =
    openapi.items(openapi.at(openapi.parse(body), ["matches"]))
  assert openapi.at(hit, ["link"])
    == openapi.Text("/app/c/" <> name <> "#turn-" <> turn)
  assert openapi.at(hit, ["source"]) == openapi.Text("question")
  assert openapi.at(hit, ["snippet"]) == openapi.Text(query)
  let assert Ok(_) = session_erasure.erase(db, [name])
  assert search(ctx, people.local_user, query) == "{\"matches\":[]}"
}

pub fn a_team_member_finds_only_their_turn_and_only_while_a_member_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  let #(ctx, signed_in, id) = browser.company(ctx, "Ann")
  let assert Ok(ann) = people.find_person(ctx.people, person_id: id)
  let bob = company.someone(db, "Bob")
  use admin <- company.with_administrator(db)
  let team = company.team_of(db, admin, ann.id)
  company.lead(db, admin, team, bob.id)
  let name = support.fresh("same")
  let #(_, turn) =
    exchange(
      ctx,
      ann,
      Some(team),
      name,
      "When?",
      "{\"text\":\"Due \\\"Friday\\\"\"}",
    )
  let _ = exchange(ctx, bob, Some(team), name, "When?", "Due today")
  let request =
    browser.ask(signed_in, Post, "/api/v1/session-search")
    |> browser.with_key(signed_in.form_key)
    |> simulate.json_body(json.object([#("query", json.string("due"))]))
  let assert #(200, body) = support.send(ctx, request)
  let assert Some([hit]) =
    openapi.items(openapi.at(openapi.parse(body), ["matches"]))
  assert openapi.at(hit, ["source"]) == openapi.Text("reply")
  assert openapi.at(hit, ["snippet"]) == openapi.Text("Due \"Friday\"")
  assert search(ctx, ann, "text") == "{\"matches\":[]}"
  assert openapi.at(hit, ["turn_id"]) == openapi.Text(turn)
  assert openapi.at(hit, ["link"])
    == openapi.Text("/app/t/" <> team <> "/" <> name <> "#turn-" <> turn)
  let assert #(200, conversation) =
    support.send(
      ctx,
      browser.ask(
        signed_in,
        Get,
        "/api/v1/teams/" <> team <> "/sessions/" <> name,
      ),
    )
  assert string.contains(conversation, turn)
  assert search(ctx, bob, "Friday") == "{\"matches\":[]}"
  let assert Ok(administrator) =
    people.find_person(ctx.people, person_id: admin)
  assert search(ctx, administrator, "Friday") == "{\"matches\":[]}"
  let assert Ok(_) =
    rights.change_role(
      rights.postgres(db),
      scope: "team/" <> team,
      member: ann.id,
      role: None,
      seen: 1,
      person: admin,
    )
  assert support.send(ctx, request) == #(200, "{\"matches\":[]}")
}

pub fn no_other_inputs_and_no_unbounded_or_empty_query_test() -> Nil {
  use db <- support.with_database
  let ctx = support.hub(db, None)
  let call = fn(fields) {
    support.send(
      ctx,
      support.post(
        "/api/v1/session-search",
        support.access_token,
        "search",
        fields,
      ),
    )
  }
  let field = fn(text) { #("query", json.string(text)) }
  let assert #(200, _) = call([field(string.repeat("a", 200))])
  use invalid <- list.each([
    [],
    [field(" ")],
    [field("a\u{0000}")],
    [field(string.repeat("a", 201))],
    [field("private"), #("person", json.string("bob"))],
  ])
  assert call(invalid) == #(422, "{\"error\":\"invalid_query\"}")
}
