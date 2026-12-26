import wiki/merge
import wiki_page.{Statement}

pub fn a_late_older_fact_is_already_superseded_test() -> Nil {
  let friday = "2026-05-14 conversation:release:10"
  let monday = "2026-05-11 memory:42"
  assert merge.present([
      merge.Fact("Ships Friday", friday, False, "date"),
      merge.Fact("In Paris", monday, False, "place"),
      merge.Fact("Ships Monday", monday, False, "date"),
    ])
    == [
      Statement("Ships Friday", friday, False),
      Statement("In Paris", monday, False),
      Statement("[Superseded 2026-05-14] Ships Monday", monday, False),
    ]
}

pub fn the_larger_sequence_of_the_same_day_is_newer_test() -> Nil {
  let first = "2026-05-14 conversation:release:9"
  let second = "2026-05-14 conversation:release:10"
  assert merge.present([
      merge.Fact("Ships Tuesday", second, False, "date"),
      merge.Fact("Ships Friday", first, False, "date"),
    ])
    == [
      Statement("Ships Tuesday", second, False),
      Statement("[Superseded 2026-05-14] Ships Friday", first, False),
    ]
}

pub fn record_ids_are_not_message_sequences_test() -> Nil {
  let first = "2026-05-14 memory:42"
  let second = "2026-05-14 memory:1"
  assert merge.present([
      merge.Fact("Ships Friday", first, False, "date"),
      merge.Fact("Ships Tuesday", second, False, "date"),
    ])
    == [
      Statement("[Superseded 2026-05-14] Ships Friday", first, False),
      Statement("Ships Tuesday", second, False),
    ]
}

pub fn a_correction_does_not_adopt_the_other_quotes_test() -> Nil {
  let older = "2026-05-11 memory:42"
  let source = "2026-05-14 conversation:release:10"
  let monday = merge.Fact("Ships Monday", older, False, "date")
  let friday = merge.Fact("Ships Friday", source, False, "date")
  let place = merge.Fact("In Paris", source, False, "place")
  assert merge.by_person([monday, friday, place], [
      #("[Superseded 2026-05-14] Ships Monday", older),
      #("Ships Friday", source),
      #("In Rome", source),
    ])
    == #([monday, friday, merge.Fact("In Rome", source, True, "")], [source])
}

pub fn a_second_source_is_not_a_replay_and_keeps_its_evidence_test() -> Nil {
  let one = merge.Fact("Ships Monday", "2026-05-11 memory:42", False, "date")
  let two = merge.Fact(..one, source: "2026-05-14 conversation:release:10")
  assert merge.collected([one], two) == [one, two]
  assert merge.collected([one, two], merge.Fact(..one, topic: "new"))
    == [one, two]
  let human = merge.Fact("Ships Monday", "person:alice", True, "")
  assert merge.collected([human], two) == [human]
}

pub fn an_automatic_update_keeps_what_a_person_wrote_test() -> Nil {
  let current = [
    merge.Fact("The release is on Friday", "person:olga", True, ""),
    merge.Fact("The project uses Gleam", "memory:1", False, ""),
  ]
  assert merge.automatic(
      current,
      [#("The release is on Monday", "memory:2")],
      withdrawn: [],
    )
    == [
      merge.Fact("The release is on Friday", "person:olga", True, ""),
      merge.Fact("The release is on Monday", "memory:2", False, ""),
    ]
}

pub fn a_withdrawn_source_gives_nothing_again_test() -> Nil {
  let current = [merge.Fact("Mine", "person:olga", True, "")]
  assert merge.automatic(current, [#("Wrong", "memory:1")], withdrawn: [
      "memory:1",
    ])
    == current
}

pub fn a_person_owns_what_they_changed_and_not_what_they_left_test() -> Nil {
  let current = [
    merge.Fact("Kept", "memory:1", False, ""),
    merge.Fact("Wrong", "memory:2", False, ""),
  ]
  assert merge.by_person(current, [
      #("Kept", "memory:1"),
      #("Right", "memory:2"),
    ])
    == #(
      [
        merge.Fact("Kept", "memory:1", False, ""),
        merge.Fact("Right", "memory:2", True, ""),
      ],
      ["memory:2"],
    )
}
