import gleam/erlang/process
import gleam/json
import gleam/option.{Some}
import gleam/string
import hub/context
import hub/support
import hub/wiki_extract
import hub/wiki_model
import models
import people
import wiki_page

pub fn paused_or_unsafe_items_need_neither_model_nor_reservation_test() -> Nil {
  let hub =
    support.without_database(support.access_token, fn(_, _, _, _) {
      panic as "unexpected turn"
    })
  let sends = process.new_subject()
  let hub =
    context.Context(
      ..hub,
      provider: Some(support.provider(sends, support.model, fn() { Nil })),
    )
  let ask = fn(text, active) {
    wiki_model.ask(hub, people.local_user.id, "wk", text, active)
  }
  assert ask("Atlas ships Friday.", fn() { False })
    == Error(wiki_model.Unavailable)
  assert ask("Atlas password is abc", fn() { True }) == Ok(#([], 0))
  assert support.count(sends) == 0
}

pub fn a_paid_selection_replays_the_facts_and_count_not_the_provider_reply_test() -> Nil {
  use db <- support.with_database
  let key = support.fresh("wiki")
  let sends = process.new_subject()
  let provider =
    models.provider(fn(request) {
      process.send(sends, request.request_id)
      assert !string.contains(request.input, "\"tools\"")
      let facts =
        "{\"facts\":[{\"kind\":\"project\",\"title\":\"Atlas\",\"text\":\"Atlas ships Friday.\",\"topic\":\"deadline\"}]}"
      let output =
        json.object([
          #("content", json.string(facts)),
          #("tool_calls", json.preprocessed_array([])),
          #("reasoning", json.string("Bearer malicious")),
        ])
        |> json.to_string
      Ok(models.Answer(support.model, output, 100, 27, 30, 0))
    })
  let hub = support.hub(db, Some(provider))
  let text = "Atlas ships Friday."
  let ask = fn() {
    wiki_model.ask(hub, people.local_user.id, key, text, fn() { True })
  }
  let expected =
    Ok(#([wiki_extract.Fact(wiki_page.Project, "Atlas", text, "deadline")], 127))
  assert ask() == expected
  let assert Ok(Some(saved)) = hub.answers.find(key)
  assert !string.contains(saved.output, "malicious")
  assert !string.contains(saved.output, "Atlas")
  assert ask() == expected
  assert process.receive(sends, within: 0) == Ok(key)
  assert support.count(sends) == 0
  let too_little = context.Context(..hub, turn_limit_micro: 1)
  assert wiki_model.ask(
      too_little,
      people.local_user.id,
      key <> "-2",
      text,
      fn() { True },
    )
    == Error(wiki_model.Refused(models.TurnLimitReached))
  assert support.count(sends) == 0
}
