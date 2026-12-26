//// Slice: reserve a paid model request, send it and settle it once. A
//// temporary refusal of the provider may be followed by another send under the
//// next request id; every interrupted attempt keeps its maximum counted. The
//// answer of each attempt is stored before it is settled, so a replay repeats
//// the charge, never the call. An unsettled send too old to be in flight with
//// no saved answer was abandoned: the next id takes its place (ADR-0047).

import gleam/bit_array
import gleam/bool
import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import models/complete/billing
import models/complete/retry
import models/complete/series
import models/domain
import models/input
import models/ports

/// One request of a turn. A repeat has to bring the same `request_id` and
/// `input`.
pub type Command {
  Command(
    request_id: String,
    turn_id: String,
    account: String,
    period: String,
    route: String,
    input: String,
    /// Gives an image of the turn of this request by its name.
    image: fn(String) -> Result(ports.Image, ports.ImageError),
    turn_limit_micro: Int,
    turn_request_limit: Int,
    /// Gets the request id of an attempt and the next part of its text. The
    /// parts of two attempts never belong to one text. A replay shows nothing.
    show: Option(fn(String, String) -> Result(Nil, ports.NotShown)),
  )
}

/// A paid answer. `save_failure` says that it could not be kept for a replay.
pub type Completion {
  Completion(
    model: String,
    output: String,
    billing: billing.Billing,
    save_failure: Option(ports.AnswerError),
    /// Codes of the interrupted attempts after which the request was sent
    /// again, in the order of the attempts. `no_answer` is an abandoned one.
    retries: List(String),
  )
}

/// Why there is no answer. Every one but `OutcomeUnknown` means that the last
/// attempt was not sent.
pub type Refusal {
  AdmissionDenied(code: String)
  RouteNotAllowed
  /// The input is not text messages and tools. Nothing was reserved.
  InvalidInput
  /// The input names an image, and the model sees none.
  ImagesNotAllowed
  /// The input names an image that the turn does not have.
  UnknownImage
  /// The images could not be read; `detail` says why. Nothing was reserved.
  ImagesUnavailable(detail: String)
  BudgetExhausted
  PersonLimitReached
  TeamLimitReached
  KeyLimitReached
  TurnLimitReached
  TurnRequestsExhausted
  RequestIdReused
  AlreadyRequested
  AlreadyReleased
  MeterUnavailable
  MeterRefused(detail: String)
  /// The answers store could not be read; `detail` says why. This call sent
  /// nothing.
  AnswersUnavailable(detail: String)
  /// No complete answer came. The reservation keeps its full maximum.
  /// `retries` are the interrupted attempts that were sent again before this
  /// one.
  OutcomeUnknown(code: String, retries: List(String))
}

/// What stays the same for all attempts of one request.
type Job {
  Job(
    meter: ports.Meter,
    answers: ports.Answers,
    provider: ports.Provider,
    policy: retry.Policy,
    timer: ports.Timer,
    route: domain.Route,
    command: Command,
    input: input.Checked,
    images: Dict(String, ports.Image),
    maximum_micro: Int,
    digest: String,
    go_on: fn() -> Bool,
  )
}

/// `go_on` is asked after the pause, before every repeated send: the caller may
/// have no use for the answer any more.
pub fn handle(
  meter: ports.Meter,
  answers: ports.Answers,
  provider: ports.Provider,
  policy: retry.Policy,
  timer: ports.Timer,
  allowed_route: domain.Route,
  command: Command,
  go_on go_on: fn() -> Bool,
) -> Result(Completion, Refusal) {
  use <- bool.guard(
    when: command.route != domain.name(allowed_route),
    return: Error(RouteNotAllowed),
  )
  use asked <- result.try(
    input.parse(command.input) |> result.replace_error(InvalidInput),
  )
  let names = input.images(input.content(asked))
  let job =
    Job(
      meter:,
      answers:,
      provider:,
      policy:,
      timer:,
      route: allowed_route,
      command:,
      input: input.with_prefix(asked, domain.prefix_messages(allowed_route)),
      images: dict.new(),
      maximum_micro: domain.maximum_micro(
        allowed_route,
        command.input,
        images: list.length(names),
      ),
      digest: domain.request_digest(allowed_route, command.input),
      go_on:,
    )
  use found <- result.try(
    answers.find(command.request_id) |> result.map_error(answers_refusal),
  )
  case found {
    Some(saved) -> replay(job, command.request_id, saved, [])
    None -> {
      // Only here: an answer that is paid and saved needs no images.
      use <- bool.guard(
        when: names != [] && domain.image_tokens(allowed_route) == 0,
        return: Error(ImagesNotAllowed),
      )
      use images <- result.try(
        list.try_map(names, fn(name) {
          command.image(name) |> result.map(fn(image) { #(name, image) })
        })
        |> result.map_error(image_refusal),
      )
      let job = Job(..job, images: dict.from_list(images))
      attempt(job, number: 1, sends: 1, started_ms: None, retries: [])
    }
  }
}

fn replay(
  job: Job,
  request_id: String,
  saved: ports.SavedAnswer,
  retries: List(String),
) -> Result(Completion, Refusal) {
  use <- bool.guard(
    when: saved.input_digest != job.digest,
    return: Error(RequestIdReused),
  )
  let answer =
    domain.Answer(
      model: saved.model,
      output: saved.output,
      input_tokens: saved.input_tokens,
      output_tokens: saved.output_tokens,
      cache: saved.cache,
    )
  Ok(finish(job, request_id, answer, None, retries))
}

/// One send with its own request id, reservation, answer and settlement.
/// `number` picks the id; `sends` counts the sends of this call, which the
/// policy limits. The pause and the window count from `started_ms`, the first.
fn attempt(
  job: Job,
  number number: Int,
  sends sends: Int,
  started_ms started_ms: Option(Int),
  retries retries: List(String),
) -> Result(Completion, Refusal) {
  let Job(meter:, answers:, timer:, route:, command:, digest:, ..) = job
  let request_id = series.attempt_id(command.request_id, number)
  use _ <- result.try(
    meter.reserve(ports.Reserve(
      request_id: request_id,
      turn_id: command.turn_id,
      account: command.account,
      period: command.period,
      route: domain.name(route),
      request_digest: digest,
      price_version: domain.price_version(route),
      maximum_micro: job.maximum_micro,
      turn_limit_micro: command.turn_limit_micro,
      turn_request_limit: command.turn_request_limit,
    ))
    |> result.map_error(meter_refusal),
  )
  use permission <- result.try(
    series.permit(meter, job.policy, request_id)
    |> result.map_error(meter_refusal),
  )
  let pass_on = fn(reason, refusal) {
    use <- bool.guard(when: !job.go_on(), return: Error(refusal))
    let number = number + 1
    let retries = list.append(retries, [reason])
    let next_id = series.attempt_id(command.request_id, number)
    use found <- result.try(
      answers.find(next_id) |> result.map_error(answers_refusal),
    )
    case found {
      Some(saved) -> replay(job, next_id, saved, retries)
      None -> attempt(job, number:, sends:, started_ms:, retries:)
    }
  }
  use <- bool.lazy_guard(when: permission == series.Abandoned, return: fn() {
    pass_on("no_answer", AlreadyRequested)
  })
  use <- bool.lazy_guard(when: permission == series.Released, return: fn() {
    pass_on("released", AlreadyReleased)
  })
  let started_ms = case started_ms {
    Some(at) -> at
    None -> timer.now_ms()
  }
  case
    job.provider.send(ports.Request(
      request_id: request_id,
      route: domain.name(route),
      input: job.input,
      images: job.images,
      max_output_tokens: domain.max_output_tokens(route),
      cache_hints: domain.cache_hints(route),
      show: option.map(command.show, fn(show) {
        fn(text) { show(request_id, text) }
      }),
    ))
  {
    Ok(answer) -> {
      let saved =
        ports.SavedAnswer(
          input_digest: digest,
          model: answer.model,
          output: answer.output,
          input_tokens: answer.input_tokens,
          output_tokens: answer.output_tokens,
          cache: answer.cache,
          input_bytes: bit_array.byte_size(bit_array.from_string(command.input)),
          route: domain.name(route),
        )
      let save_failure = case answers.save(request_id, saved) {
        Ok(Nil) -> None
        Error(error) -> Some(error)
      }
      Ok(finish(job, request_id, answer, save_failure, retries))
    }
    Error(ports.Interrupted(failure: failure)) -> {
      let code = domain.failure_code(failure)
      let elapsed_ms = timer.now_ms() - started_ms
      let unknown = Error(OutcomeUnknown(code: code, retries: retries))
      case retry.decide(job.policy, sends, elapsed_ms, failure) {
        retry.Stop -> unknown
        retry.Repeat(after_ms:) -> {
          timer.sleep(after_ms)
          use <- bool.guard(when: !job.go_on(), return: unknown)
          attempt(
            job,
            number: number + 1,
            sends: sends + 1,
            started_ms: Some(started_ms),
            retries: list.append(retries, [code]),
          )
        }
      }
    }
  }
}

fn finish(
  job: Job,
  request_id: String,
  answer: domain.Answer,
  save_failure: Option(ports.AnswerError),
  retries: List(String),
) -> Completion {
  let Job(meter:, timer:, route:, maximum_micro:, ..) = job
  let billing =
    billing.settle(meter, timer, route, request_id, answer, maximum_micro)
  Completion(
    model: answer.model,
    output: answer.output,
    billing:,
    save_failure:,
    retries:,
  )
}

fn answers_refusal(error: ports.AnswerError) -> Refusal {
  case error {
    ports.AnswersUnavailable -> AnswersUnavailable(detail: "store unreachable")
    ports.AnswersFailed(detail:) -> AnswersUnavailable(detail:)
  }
}

fn image_refusal(error: ports.ImageError) -> Refusal {
  case error {
    ports.UnknownImage -> UnknownImage
    ports.ImagesUnavailable(detail:) -> ImagesUnavailable(detail:)
  }
}

pub fn meter_refusal(error: ports.MeterError) -> Refusal {
  case error {
    ports.AdmissionDenied(code) -> AdmissionDenied(code)
    ports.BudgetExhausted -> BudgetExhausted
    ports.PersonLimitReached -> PersonLimitReached
    ports.TeamLimitReached -> TeamLimitReached
    ports.KeyLimitReached -> KeyLimitReached
    ports.TurnLimitReached -> TurnLimitReached
    ports.TurnRequestsExhausted -> TurnRequestsExhausted
    ports.RequestIdReused -> RequestIdReused
    ports.AlreadyRequested | ports.AlreadySettled -> AlreadyRequested
    ports.AlreadyReleased -> AlreadyReleased
    ports.MeterUnavailable -> MeterUnavailable
    ports.MeterRefused(detail:) -> MeterRefused(detail: detail)
  }
}
