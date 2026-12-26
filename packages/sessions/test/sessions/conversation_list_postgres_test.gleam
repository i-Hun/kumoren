//// The list of conversations, their names and their removal on a real
//// PostgreSQL. Other tests share the database, so a test looks at sessions of
//// its own.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import pog
import sessions
import sessions/support
import storage

fn page(db: pog.Connection, ids: List(String)) -> List(#(String, String)) {
  let assert Ok(page) = sessions.conversations.page_of(db, ids, None, 100)
  assert page.next == None
  list.map(page.entries, fn(entry) { #(entry.session_id, entry.title) })
}

fn ids_of(entries: List(#(String, String))) -> List(String) {
  list.map(entries, fn(entry) { entry.0 })
}

/// Every session of the pages, in order.
fn walk(
  read: fn(Option(position)) -> #(List(String), Option(position)),
  after: Option(position),
) -> List(List(String)) {
  let #(ids, next) = read(after)
  case next {
    None -> [ids]
    Some(_) -> [ids, ..walk(read, next)]
  }
}

fn rename(db: pog.Connection, id: String, text: String) -> Bool {
  let assert Some(title) = sessions.conversations.title(text)
  let assert Ok(found) = sessions.conversations.rename(db, id, title)
  found
}

pub fn the_newest_last_message_comes_first_test() -> Nil {
  use _, messages, db <- support.with_turns
  let assert [a, b, c] = support.ids("list", 3)
  list.each([a, b, c], support.message(messages, _, "Hello"))
  support.message(messages, a, "Again")
  // `c` is not asked for, and an unknown id is not there.
  assert ids_of(page(db, [a, b, "unknown"])) == [a, b]
  assert ids_of(page(db, [a, b, c])) == [a, c, b]
  assert page(db, []) == []
}

pub fn the_time_is_that_of_the_last_message_test() -> Nil {
  use _, messages, db <- support.with_turns
  let id = support.fresh("list")
  let micros = fn() {
    let assert Ok(page) = sessions.conversations.page_of(db, [id], None, 1)
    let assert [entry] = page.entries
    entry.last_message_micros
  }
  support.message(messages, id, "One")
  let first = micros()
  support.message(messages, id, "Two")
  assert micros() > first
  // After 2026-01-01 and in microseconds.
  assert first > 1_767_225_600_000_000
  assert first < 17_672_256_000_000_000
}

pub fn pages_have_no_gap_and_no_repeat_at_one_moment_test() -> Nil {
  use _, _, db <- support.with_turns
  let #(first, second) = #(support.ids("list", 3), support.ids("list", 4))
  at_one_moment(db, first)
  at_one_moment(db, second)
  let ids = list.append(first, second)
  let newest_first = fn(ids) { list.sort(ids, string.compare) |> list.reverse }
  let read = fn(after) {
    let assert Ok(page) = sessions.conversations.page_of(db, ids, after, 2)
    #(list.map(page.entries, fn(entry) { entry.session_id }), page.next)
  }
  let pages = walk(read, None)
  assert list.map(pages, list.length) == [2, 2, 2, 1]
  assert list.flatten(pages)
    == list.append(newest_first(second), newest_first(first))
}

/// The messages of one transaction have one time.
fn at_one_moment(db: pog.Connection, ids: List(String)) -> Nil {
  let assert Ok(Nil) =
    storage.transaction(db, on_failure: fn(failure) { failure }, run: fn(tx) {
      let #(messages, _) = sessions.in_transaction(tx, False)
      list.each(ids, support.message(messages, _, "Hello"))
      Ok(Nil)
    })
  Nil
}

pub fn a_full_last_page_has_no_next_test() -> Nil {
  use _, messages, db <- support.with_turns
  let ids = support.ids("list", 2)
  list.each(ids, support.message(messages, _, "Hello"))
  let assert Ok(page) = sessions.conversations.page_of(db, ids, None, 2)
  assert list.length(page.entries) == 2
  assert page.next == None
}

pub fn every_session_but_some_test() -> Nil {
  use _, messages, db <- support.with_turns
  let assert [a, b, c] = support.ids("list", 3)
  list.each([a, b, c], support.message(messages, _, "Hello"))
  let assert Ok(page) = sessions.conversations.page_except(db, [b], None, 1)
  assert list.map(page.entries, fn(entry) { entry.session_id }) == [c]
  let assert Ok(page) =
    sessions.conversations.page_except(db, [b], page.next, 1)
  assert list.map(page.entries, fn(entry) { entry.session_id }) == [a]
  let assert Ok(page) = sessions.conversations.page_except(db, [], None, 3)
  assert list.map(page.entries, fn(entry) { entry.session_id }) == [c, b, a]
}

pub fn a_position_made_by_hand_is_checked_test() -> Nil {
  use _, messages, db <- support.with_turns
  let id = support.fresh("list")
  support.message(messages, id, "Hello")
  let position = sessions.conversations.position
  let largest = 9_223_372_036_854_775_807
  let assert Some(late) = position(largest, "z")
  let assert Ok(page) = sessions.conversations.page_of(db, [id], Some(late), 1)
  assert list.length(page.entries) == 1
  assert position(largest + 1, "z") == None
  assert position(-1, "z") == None
  assert position(1, "") == None
  assert position(1, "a\u{0000}") == None
}

pub fn the_first_message_names_a_conversation_until_a_person_does_test() -> Nil {
  use _, messages, db <- support.with_turns
  let id = support.fresh("list")
  // More whitespace than the part of the message that is read.
  let blank = string.repeat(" \t\r\n\u{00A0}\u{2003}", 1000)
  support.message(messages, id, blank <> "  First \\ 'line'\nmore")
  support.message(messages, id, "Second")
  assert page(db, [id]) == [#(id, "First \\ 'line'")]
  assert rename(db, id, "Mine")
  support.message(messages, id, "Third")
  assert page(db, [id]) == [#(id, "Mine")]
  assert rename(db, id, "Mine")
  assert rename(db, id, "Other")
  assert page(db, [id]) == [#(id, "Other")]
}

/// Only blank characters are trimmed, not letters that an escape could name.
pub fn no_letter_is_lost_at_the_beginning_test() -> Nil {
  use _, messages, db <- support.with_turns
  use text <- list.each(["very", "nut", "tea", "fit", "u0085", "\\n"])
  let id = support.fresh("list")
  support.message(messages, id, text)
  assert page(db, [id]) == [#(id, text)]
}

pub fn a_very_long_first_line_is_cut_test() -> Nil {
  use _, messages, db <- support.with_turns
  let id = support.fresh("list")
  support.message(messages, id, string.repeat("a", 32_000))
  assert page(db, [id]) == [#(id, string.repeat("a", 79) <> "…")]
}

pub fn a_removed_conversation_is_hidden_until_a_new_message_test() -> Nil {
  use turns, messages, db <- support.with_turns
  let assert [id, other] = support.ids("list", 2)
  support.message(messages, id, "Hello")
  support.message(messages, other, "Hello")
  let assert Ok(before) = sessions.read_session(turns, session_id: id)
  assert sessions.conversations.remove(db, id) == Ok(True)
  assert ids_of(page(db, [id, other])) == [other]
  let assert Ok(rest) = sessions.conversations.page_except(db, [], None, 1)
  assert list.map(rest.entries, fn(entry) { entry.session_id }) == [other]
  // Its text stays, and neither a second removal nor a name shows it again.
  assert sessions.read_session(turns, session_id: id) == Ok(before)
  assert sessions.conversations.remove(db, id) == Ok(True)
  assert rename(db, id, "Mine")
  assert ids_of(page(db, [id, other])) == [other]
  support.message(messages, id, "Again")
  assert page(db, [id, other]) == [#(id, "Mine"), #(other, "Hello")]
  assert sessions.conversations.remove(db, id) == Ok(True)
  assert ids_of(page(db, [id, other])) == [other]
}

pub fn a_running_turn_goes_on_after_the_removal_test() -> Nil {
  use turns, messages, db <- support.with_turns
  support.drain(turns, 1)
  let id = support.fresh("list")
  let turn_id = support.claimed_turn(turns, messages, id, "Hello")
  assert sessions.conversations.remove(db, id) == Ok(True)
  assert sessions.complete_turn(
      turns,
      turn_id:,
      claim_number: 1,
      answer: "Answer",
      private_draft: "",
    )
    == Ok(sessions.Completed)
  assert support.state(turns, id) == sessions.Done("Answer", "")
}

pub fn an_unknown_session_is_neither_renamed_nor_removed_test() -> Nil {
  use _, _, db <- support.with_turns
  let id = support.fresh("list")
  assert !rename(db, id, "Mine")
  assert sessions.conversations.remove(db, id) == Ok(False)
}

pub fn both_changes_belong_to_the_transaction_of_the_caller_test() -> Nil {
  use _, messages, db <- support.with_turns
  let id = support.fresh("list")
  support.message(messages, id, "Hello")
  let assert Error(storage.Unavailable) =
    storage.transaction(db, on_failure: fn(failure) { failure }, run: fn(tx) {
      assert rename(tx, id, "Mine")
      assert sessions.conversations.remove(tx, id) == Ok(True)
      Error(storage.Unavailable)
    })
  assert page(db, [id]) == [#(id, "Hello")]
}
