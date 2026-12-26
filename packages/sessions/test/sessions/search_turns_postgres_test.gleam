import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleam/time/timestamp
import session_imports
import session_matches
import sessions
import sessions/support

pub fn only_visible_turns_and_never_drafts_or_wildcards_test() -> Nil {
  use turns, messages, db <- support.with_turns
  support.drain(turns, 0)
  let mine = support.fresh("own")
  let other = support.fresh("other")
  let question = string.repeat("x", 500) <> "Cost: 30%_More?"
  let turn = support.claimed_turn(turns, messages, mine, question)
  let assert Ok(sessions.Completed) =
    sessions.complete_turn(turns, turn, 1, "No, 30 percent", "Private notes")
  let assert Some(query) = session_matches.query("30%_more")
  assert session_matches.find(db, [other], query) == Ok([])
  let assert Ok([match]) = session_matches.find(db, [mine], query)
  assert match.turn_id == turn
  assert match.question
  assert string.contains(match.snippet, "30%_More?")
  assert string.length(match.snippet) <= 320
  let assert Some(draft) = session_matches.query("Private")
  assert session_matches.find(db, [mine], draft) == Ok([])
  let assert Some(wildcard) = session_matches.query("30%percent")
  assert session_matches.find(db, [mine], wildcard) == Ok([])
  let assert Ok(True) = sessions.conversations.remove(db, mine)
  assert session_matches.find(db, [mine], query) == Ok([])
}

pub fn only_a_sole_string_text_field_unwraps_an_imported_answer_test() -> Nil {
  use _, _, db <- support.with_turns
  let detailed = "{\"text\":\"Summary\",\"detail\":\"Breakdown\"}"
  let numeric = "{\"text\":42}"
  let cases = [
    #(detailed, "Breakdown", detailed),
    #(numeric, "text", numeric),
    #("{\"text\":\"Just the answer\"}", "answer", "Just the answer"),
  ]
  use example <- list.each(cases)
  let #(answer, term, snippet) = example
  let mine = support.fresh("own")
  let assert Ok(_) =
    session_imports.exchange(
      db,
      session_id: mine,
      id: support.fresh("exchange"),
      text: "Why?",
      answer:,
      sandbox_name: "local",
      at: timestamp.system_time(),
    )
  let assert Some(query) = session_matches.query(term)
  let assert Ok([hit]) = session_matches.find(db, [mine], query)
  assert hit.snippet == snippet
}

pub fn newest_twenty_matching_turns_with_one_hit_each_test() -> Nil {
  use _, _, db <- support.with_turns
  let mine = support.fresh("own")
  let ids = support.ids("exchange", 21)
  let at = timestamp.system_time()
  list.each(ids, fn(id) {
    let assert Ok(_) =
      session_imports.exchange(
        db,
        session_id: mine,
        id:,
        text: "Why?",
        answer: "Why not?",
        sandbox_name: "local",
        at:,
      )
    Nil
  })
  let assert Some(query) = session_matches.query("why")
  let assert Ok(found) = session_matches.find(db, [mine], query)
  assert list.map(found, fn(hit) { hit.turn_id })
    == list.reverse(ids)
    |> list.take(20)
    |> list.map(fn(id) { "import-" <> id })
}

pub fn the_query_is_bounded_and_trimmed_test() -> Nil {
  assert session_matches.query("  ") == None
  assert session_matches.query(string.repeat("a", 201)) == None
  assert session_matches.query("a\u{0000}") == None
  assert session_matches.query(" hello ") == session_matches.query("hello")
}
