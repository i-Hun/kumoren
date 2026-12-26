//// Whether a refused model call may be sent again. Pure: the policy, the
//// number of the attempt that just failed and its kind of failure decide; the
//// handler only asks. A second send is refused when the answer may already be
//// paid for (ADR-0026, ADR-0042). The exception is a repeat of an abandoned send,
//// which `series` allows under a new reservation (ADR-0047).

import gleam/bool
import gleam/int
import gleam/list
import gleam/result
import models/domain

/// ADR-0026 allows no more than three sends of one request.
const max_attempts_maximum = 3

/// The statuses that say the provider did not make an answer: a repeat cannot
/// buy the same answer twice. A timeout (408) and a gateway error (502, 504)
/// are not among them: the answer may have been made and paid for.
const repeatable_statuses = [429, 500, 503, 529]

/// Checked limits of a series. Only `policy` can build one.
pub opaque type Policy {
  Policy(max_attempts: Int, first_pause_ms: Int, send_ms: Int, window_ms: Int)
}

/// Why there is no policy.
pub type Invalid {
  /// A configuration value no request can use. The field is named.
  InvalidField(field: String)
}

/// What follows a failed attempt.
pub type Decision {
  /// Send the request again under the next request id after the pause.
  Repeat(after_ms: Int)
  Stop
}

/// `send_ms` is how long one send may take and `window_ms` the time a caller
/// waits for an answer, counted from the start of the first send.
pub fn policy(
  max_attempts max_attempts: Int,
  first_pause_ms first_pause_ms: Int,
  send_ms send_ms: Int,
  window_ms window_ms: Int,
) -> Result(Policy, Invalid) {
  use _ <- result.try(
    case max_attempts >= 1 && max_attempts <= max_attempts_maximum {
      True -> Ok(Nil)
      False -> Error(InvalidField(field: "max_attempts"))
    },
  )
  use _ <- result.try(check_positive(first_pause_ms, "first_pause_ms"))
  use _ <- result.try(check_positive(send_ms, "send_ms"))
  use _ <- result.try(check_positive(window_ms, "window_ms"))
  Ok(Policy(max_attempts:, first_pause_ms:, send_ms:, window_ms:))
}

/// A send ends within `send_ms`, so an older one without a saved answer is in
/// flight nowhere. The margin covers the save of the answer.
pub fn abandoned_after_ms(policy: Policy) -> Int {
  policy.send_ms + 5000
}

/// A pause that did not fit, a transport error or an abandoned attempt
/// cannot authorize a different model. Only actual refusals count.
pub fn exhausted(policy: Policy, sends: Int, failure: domain.Failure) -> Bool {
  sends == policy.max_attempts && explicit(failure)
}

pub fn explicit(failure: domain.Failure) -> Bool {
  case failure {
    domain.Refused(status:, wait:) ->
      wait != domain.Unreadable && list.contains(repeatable_statuses, status)
    domain.NotConnected | domain.Lost(_) | domain.Unusable(_) -> False
  }
}

pub fn fits(primary: Policy, spare: Policy, elapsed_ms: Int) -> Bool {
  elapsed_ms + spare.send_ms <= primary.window_ms
}

/// `attempt` is the number of the attempt that just failed, counting from 1.
/// `elapsed_ms` is the time since the start of the first send.
pub fn decide(
  policy: Policy,
  attempt: Int,
  elapsed_ms: Int,
  failure: domain.Failure,
) -> Decision {
  use <- bool.guard(when: !repeatable(failure), return: Stop)
  use <- bool.guard(when: attempt >= policy.max_attempts, return: Stop)
  case asked_ms(failure) {
    Error(UnreadableWait) -> Stop
    Ok(asked) -> {
      let pause = int.max(first_pause(policy.first_pause_ms, attempt), asked)
      case elapsed_ms + pause + policy.send_ms > policy.window_ms {
        True -> Stop
        False -> Repeat(after_ms: pause)
      }
    }
  }
}

fn repeatable(failure: domain.Failure) -> Bool {
  case failure {
    domain.NotConnected -> True
    domain.Refused(status:, ..) -> list.contains(repeatable_statuses, status)
    domain.Lost(_) | domain.Unusable(_) -> False
  }
}

type NoPause {
  UnreadableWait
}

/// What the provider asked to wait. Without an ask our own pause holds;
/// an ask that cannot be read stops the series.
fn asked_ms(failure: domain.Failure) -> Result(Int, NoPause) {
  case failure {
    domain.Refused(wait: domain.AskedMs(ms), ..) -> Ok(ms)
    domain.Refused(wait: domain.Unreadable, ..) -> Error(UnreadableWait)
    domain.Refused(wait: domain.NotAsked, ..) | domain.NotConnected -> Ok(0)
    domain.Lost(_) | domain.Unusable(_) -> Ok(0)
  }
}

/// The pause grows with every failed attempt: `first * 2^(attempt-1)`.
fn first_pause(first_pause_ms: Int, attempt: Int) -> Int {
  pause_after(first_pause_ms, attempt - 1)
}

fn pause_after(pause: Int, doublings: Int) -> Int {
  case doublings <= 0 {
    True -> pause
    False -> pause_after(pause * 2, doublings - 1)
  }
}

fn check_positive(value: Int, field: String) -> Result(Nil, Invalid) {
  case value > 0 {
    True -> Ok(Nil)
    False -> Error(InvalidField(field: field))
  }
}
