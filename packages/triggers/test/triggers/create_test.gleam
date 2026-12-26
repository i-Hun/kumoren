import gleam/option.{type Option, None, Some}
import triggers/create/handler.{Store}
import triggers/domain.{Calendar, Draft, Once, Start}

fn calendar() -> domain.Calendar(String) {
  Calendar(
    next: fn(_, _) { Error(domain.NoMatch) },
    wall: fn(instant, _) { Ok(instant) },
    instant: fn(wall, _) { Ok(wall) },
    known: fn(_) { Ok(True) },
  )
}

fn store(count: Int) -> handler.Store(String) {
  Store(count: fn(_) { Ok(count) }, add: fn(_, _, _, _) { Ok(Nil) })
}

fn make(
  store: handler.Store(String),
  name: String,
  at: Int,
) -> Result(Option(domain.Start), handler.NotCreated(String)) {
  let draft =
    Draft(
      team: None,
      name:,
      prompt: "Do it",
      conversation: None,
      plan: Once(at),
      script: None,
      report: domain.Kept,
    )
  handler.handle(store, calendar(), id: "t1", person_id: "p1", draft:, now: 100)
}

pub fn a_checked_draft_is_stored_with_its_first_start_test() -> Nil {
  assert make(store(0), "Report", 101) == Ok(Some(Start(101, 101)))
}

pub fn what_cannot_be_is_not_stored_test() -> Nil {
  assert make(store(0), "", 101) == Error(handler.Invalid(domain.InvalidName))
  assert make(store(0), "Report", 100)
    == Error(handler.Invalid(domain.NeverStarts))
  assert make(store(domain.per_person), "Report", 101) == Error(handler.TooMany)
  let broken = Store(..store(0), count: fn(_) { Error("away") })
  assert make(broken, "Report", 101) == Error(handler.NotStored("away"))
}
