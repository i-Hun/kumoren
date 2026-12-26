import wiki/merge
import wiki_page.{Statement}

pub fn an_automatic_update_keeps_what_a_person_wrote_test() -> Nil {
  let current = [
    Statement("The release is on Friday", "person:olga", True),
    Statement("The project uses Gleam", "memory:1", False),
  ]
  assert merge.automatic(
      current,
      [#("The release is on Monday", "memory:2")],
      withdrawn: [],
    )
    == [
      Statement("The release is on Friday", "person:olga", True),
      Statement("The release is on Monday", "memory:2", False),
    ]
}

pub fn a_withdrawn_source_gives_nothing_again_test() -> Nil {
  let current = [Statement("Mine", "person:olga", True)]
  assert merge.automatic(current, [#("Wrong", "memory:1")], withdrawn: [
      "memory:1",
    ])
    == current
}

pub fn a_person_owns_what_they_changed_and_not_what_they_left_test() -> Nil {
  let current = [
    Statement("Kept", "memory:1", False),
    Statement("Wrong", "memory:2", False),
  ]
  assert merge.by_person(current, [
      #("Kept", "memory:1"),
      #("Right", "memory:2"),
    ])
    == #(
      [
        Statement("Kept", "memory:1", False),
        Statement("Right", "memory:2", True),
      ],
      ["memory:2"],
    )
}
