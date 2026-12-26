import gleam/option.{None, Some}
import gleam/result
import gleam/string
import triggers/domain.{Calendar, Cron, Draft, Once, Start}

/// Hourly wall times, on a clock that skips hour 2 and shows hour 3 then.
fn calendar() -> domain.Calendar(Nil) {
  Calendar(
    next: fn(expression, from) {
      case expression {
        "hourly" -> Ok(from / 3600 * 3600 + 3600)
        _ -> Error(domain.NoMatch)
      }
    },
    wall: fn(instant, _) { Ok(instant) },
    instant: fn(wall, _) {
      case wall {
        7200 -> Ok(10_800)
        _ -> Ok(wall)
      }
    },
    known: fn(zone) { Ok(zone == "UTC") },
  )
}

fn draft(name: String, prompt: String, plan: domain.Plan) -> domain.Draft {
  Draft(
    team: None,
    name:,
    prompt:,
    conversation: None,
    plan:,
    script: None,
    report: domain.Kept,
  )
}

pub fn a_draft_needs_a_name_and_a_prompt_test() -> Nil {
  let plan = Once(10)
  assert domain.checked(draft("  Report ", "Do it", plan))
    == Ok(draft("Report", "Do it", plan))
  assert domain.checked(draft(" ", "Do it", plan)) == Error(domain.InvalidName)
  assert domain.checked(draft("a\nb", "Do it", plan))
    == Error(domain.InvalidName)
  assert domain.checked(draft("Report", "  ", plan))
    == Error(domain.InvalidPrompt)
}

pub fn a_single_time_has_to_be_still_to_come_test() -> Nil {
  assert domain.first(calendar(), Once(100), after: 99)
    == Ok(Some(Start(100, 100)))
  assert domain.first(calendar(), Once(100), after: 100)
    == Error(domain.Refused(domain.NeverStarts))
}

pub fn an_expression_needs_a_known_zone_test() -> Nil {
  assert domain.first(calendar(), Cron("hourly", "Mars/Base"), after: 0)
    == Error(domain.Refused(domain.UnknownZone))
  assert domain.first(calendar(), Cron("never", "UTC"), after: 0)
    == Error(domain.Refused(domain.InvalidExpression))
}

pub fn two_wall_times_at_one_instant_start_once_test() -> Nil {
  // Wall 7200 is skipped and starts at 10800, which is also the next wall time.
  assert domain.following(calendar(), "hourly", "UTC", 3600)
    == Ok(Start(10_800, 7200))
  assert domain.after_run(calendar(), Cron("hourly", "UTC"), 10_800)
    == Ok(Some(Start(14_400, 14_400)))
  assert domain.after_run(calendar(), Once(5), 10) == Ok(None)
}

pub fn a_wall_time_that_is_not_later_is_passed_over_test() -> Nil {
  // The next wall time is at an instant that has passed, as after a clock jumped.
  let jumped =
    Calendar(..calendar(), instant: fn(wall, _) {
      case wall {
        14_400 -> Ok(10_800)
        _ -> Ok(wall)
      }
    })
  assert domain.following(jumped, "hourly", "UTC", 10_800)
    == Ok(Start(18_000, 18_000))
}

pub fn a_script_is_some_text_of_a_bounded_length_test() -> Nil {
  let with = fn(script) {
    let base = draft("Report", "Do it", Once(10))
    domain.checked(domain.Draft(..base, script: Some(script)))
    |> result.replace(Nil)
  }
  assert with("df -h") == Ok(Nil)
  assert with("  ") == Error(domain.InvalidScript)
  assert with(string.repeat("a", domain.script_limit + 1))
    == Error(domain.InvalidScript)
}
