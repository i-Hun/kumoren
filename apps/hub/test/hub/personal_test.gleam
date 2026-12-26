import gleam/dict
import gleam/dynamic/decode
import gleam/json
import gleam/list
import gleam/option.{None}
import gleam/string
import hub/answer
import hub/config
import hub/context.{Context}
import hub/support
import identity
import mcp_hub
import sessions

const url = "http://launcher:4001"

const secret = "launcher-0123456789abcdef0123456789abcdef"

fn hub() -> context.Context {
  let settings =
    dict.from_list([
      #("KUMONREN_LAUNCHER_URL", url),
      #("LAUNCHER_TOKEN", secret),
      ..support.settings()
    ])
  let assert Ok(config) = config.read(support.reader(settings))
  let ctx = context.build(support.database(), config, None)
  support.drain(ctx)
  Context(..ctx, claim_seconds: 900)
}

fn grant(ctx: context.Context, body: String) -> identity.Grant {
  let assert Ok(grant) =
    identity.verify_turn_token(
      ctx.turn_key,
      ctx.clock,
      support.text_of(body, "token"),
      support.text_of(body, "turn_id"),
    )
  grant
}

pub fn personal_claim_only_grants_the_local_sandbox_test() -> Nil {
  let ctx = hub()
  let #(_, body) = support.open_and_claim(ctx, support.fresh("s"))
  let signed = grant(ctx, body)
  assert signed.agent == "personal"
  assert signed.tools == ["ask", "schedule", "wake", "session_search"]
  assert json.parse(body, decode.at(["tools"], decode.list(decode.string)))
    == Ok(signed.tools)
  assert !string.contains(body, secret)
  let field = fn(name) {
    json.parse(body, decode.at(["sandbox", name], decode.string))
  }
  assert field("url") == Ok(url)
  assert field("name") == Ok("local")
  assert field("key") == Ok(identity.sandbox_key(secret:, name: "local"))
  let assert Ok(sessions.TurnFailed) =
    sessions.fail_turn(ctx.turns, signed.turn_id, signed.claim_number, "ended")
  Nil
}

pub fn comparison_claim_has_no_sandbox_test() -> Nil {
  let ctx = hub()
  let reports = Context(..ctx, reports: ["a", "b"])
  let #(_, body) = support.open_and_claim(reports, support.fresh("s"))
  let signed = grant(reports, body)
  assert signed.agent == "compare_reports"
  assert signed.tools == [mcp_hub.read_tool, "ask"]
  assert string.contains(body, "\"sandbox\":null")
  let disabled = Context(..support.hub(ctx.db, None), reports: ["a", "b"])
  let #(_, plain) = support.open_and_claim(disabled, support.fresh("s"))
  assert grant(disabled, plain).agent == "compare_reports"
  assert string.contains(plain, "\"sandbox\":null")
}

fn finish(
  ctx: context.Context,
  turn: support.Turn,
  answer: String,
) -> #(Int, String) {
  support.call(ctx, turn, turn.token, "finish", "end", [
    #("answer", json.string(answer)),
    #("private_draft", json.string("")),
  ])
}

const invalid = #(422, "{\"error\":\"invalid_answer\"}")

pub fn personal_finish_keeps_markup_as_plain_answer_text_test() -> Nil {
  let ctx = hub()
  let id = support.fresh("s")
  let turn = support.claimed(ctx, id)
  list.each(
    [
      "not json",
      "[]",
      "{}",
      "{\"text\":null}",
      "{\"text\":1}",
      "{\"text\":\" \\t\"}",
      "{\"text\":\"ok\",\"extra\":\"x\"}",
      "{\"deltas\":[]}",
    ],
    fn(bad) {
      assert finish(ctx, turn, bad) == invalid
    },
  )
  let assert #(200, _) = finish(ctx, turn, "{ \"text\" : \"<script>\\nnext\" }")
  assert support.states(ctx, id)
    == [sessions.Done("{\"text\":\"<script>\\nnext\"}", "")]
  let assert #(200, body) = support.read(ctx, id)
  let stored = decode.at(["turn", "answer"], decode.string)
  let assert Ok([stored]) =
    json.parse(body, decode.at(["messages"], decode.list(stored)))
  assert answer.personal(stored) == Ok("<script>\nnext")
}

pub fn comparison_finish_refuses_plain_text_test() -> Nil {
  let ctx = Context(..hub(), reports: ["a", "b"])
  let turn = support.claimed(ctx, support.fresh("s"))
  assert finish(ctx, turn, "{\"text\":\"ok\"}") == invalid
  let assert #(200, _) = finish(ctx, turn, "{\"deltas\":[]}")
  Nil
}

pub fn personal_text_may_contain_json_but_not_two_text_fields_test() -> Nil {
  assert answer.personal("{\"text\":\"a\",\"text\":\"b\"}")
    == Error(answer.NotOneField)
  let value = "{\"text\":\"a\",\"text\":\"b\"}\\"
  let sent = json.object([#("text", json.string(value))]) |> json.to_string
  assert answer.personal(sent) == Ok(value)
}
