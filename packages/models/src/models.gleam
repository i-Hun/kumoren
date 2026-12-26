//// Public entry of the models module. Other packages import only this file.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import models/complete/billing
import models/complete/handler
import models/complete/openai
import models/complete/retry
import models/complete/series
import models/complete/timer as timer_adapter
import models/complete/usage as usage_adapter
import models/domain
import models/find_answer/postgres as find_answer_postgres
import models/input
import models/outbound
import models/ports
import models/save_answer/postgres as save_answer_postgres
import models/transcribe/handler as transcribe_handler
import models/transcribe/openai as transcribe_openai
import pog
import storage

/// A model and its price from the configuration. Only `route` can build one.
pub type Route =
  domain.Route

/// What reserves money before a request and settles it after. Built by `meter`
/// or `guarded_meter`.
pub type Meter =
  ports.Meter

/// Why the meter refused or could not say.
pub type MeterError =
  ports.MeterError

/// The adapter must send `max_output_tokens` from the request. It must not
/// retry by itself: a second send under a new key could pay twice.
pub type Provider =
  ports.Provider

/// When a refused request may be sent again. Built only by `retry_policy`.
pub type Policy =
  retry.Policy

/// The clock and the pause of the attempts: `timer`, or a fake in tests.
pub type Timer =
  ports.Timer

/// Time on top of the timeout of the client before a send is given up. The
/// caller of `complete` waits this long more than the timeout of the model.
pub const send_grace_ms = openai.grace_ms

/// How a model call ended without a complete answer. The kind decides whether
/// a second send could buy the same answer twice.
pub type Failure {
  NotConnected
  Refused(status: Int, wait: Wait)
  Lost(code: String)
  Unusable(code: String)
}

/// What the provider asked to wait before the next request.
pub type Wait {
  NotAsked
  AskedMs(Int)
  Unreadable
}

/// Why a saved answer could not be read or kept.
pub type AnswerError =
  ports.AnswerError

/// For the log.
pub const answer_error = ports.answer_error

/// An image that a turn has shown: its media type and its bytes.
pub const image = ports.Image

/// No more of the text of an answer can be shown.
pub type NotShown =
  ports.NotShown

/// What `show` returns when nobody can see the text any more.
pub const not_shown = ports.NotShown

/// Gives an image of one turn by its name.
pub type ImageSource =
  fn(String) -> Result(ports.Image, ports.ImageError)

/// The turn has no image of this name.
pub const unknown_image = ports.UnknownImage

/// The images could not be read, and why.
pub const images_unavailable = ports.ImagesUnavailable

/// The saved answers of provider calls. An answer is stored before it is
/// settled, so a replay repeats the charge, never the call.
pub type Answers =
  ports.Answers

/// A value of the configuration that would make every request fail.
pub type Invalid {
  /// A configuration value no request can use. The field is named.
  Invalid(field: String)
}

/// One model request. `input` is a JSON object with `messages` and `tools` in
/// the OpenAI shape, text only; it never names a model or a token limit. A tool
/// result may name an image of its turn in the field `image`. Every other part
/// that is not text is refused, because the upper bound counts bytes.
pub type Request {
  Request(
    request_id: String,
    route: String,
    input: String,
    max_output_tokens: Int,
    /// The route takes `cache_control` marks.
    cache_hints: Bool,
    /// Gets the text of the answer in parts while the model writes it, all of it
    /// before the provider returns. After an `Error` it must not be called
    /// again; the answer is not affected. `None` asks for the answer as a whole.
    show: Option(fn(String) -> Result(Nil, NotShown)),
  )
}

/// An adapter without a token count passes 0; the answer is then held and the
/// maximum stays counted.
pub type Answer {
  Answer(
    model: String,
    output: String,
    /// All tokens of the input, the cached ones included.
    input_tokens: Int,
    output_tokens: Int,
    /// The part of the input that the provider read from its prompt cache and
    /// the part that it wrote into it, 0 when it has no cache.
    cached_input_tokens: Int,
    cache_write_tokens: Int,
  )
}

/// No complete answer came. The kind of failure decides whether the same
/// request may be sent again; the provider may have counted it, so the caller
/// keeps the maximum.
pub type Interrupted {
  Interrupted(failure: Failure)
}

/// A complete answer. If saving failed but settlement succeeded, a replay
/// returns `AlreadyRequested` instead of buying another answer.
pub type Completion {
  Completion(
    model: String,
    output: String,
    billing: Billing,
    save_failure: Option(AnswerError),
    /// Codes of the interrupted attempts after which the request was sent
    /// again, in the order of the attempts. `no_answer` is an abandoned one.
    retries: List(String),
  )
}

/// What the answer cost, as far as it is known.
pub type Billing {
  Charged(cost_micro: Int)
  /// The answer is paid. The maximum stays counted, unless the settlement was
  /// stored and only its reply was lost; then the real price is.
  Held(maximum_micro: Int, reason: HoldReason)
}

/// Why the maximum of a paid answer stays counted instead of its price.
pub type HoldReason {
  NoUsage
  /// The settlement may be stored. If it was, the real price is counted,
  /// otherwise the maximum stays counted.
  NotRecorded(detail: String)
}

/// Why there is no answer. Every one but `OutcomeUnknown` means that the last
/// attempt was not sent, though an earlier one may have been.
pub type Refusal {
  AdmissionDenied(code: String)
  RouteNotAllowed
  InvalidInput
  /// The input names an image, and the model sees none.
  ImagesNotAllowed
  UnknownImage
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
  /// It may have been paid; the maximum stays counted. `retries` are the
  /// interrupted attempts that were sent again before this one.
  OutcomeUnknown(code: String, retries: List(String))
}

/// Prices are microdollars per million tokens. The route sees no images;
/// `seeing` changes that.
pub fn route(
  name name: String,
  price_version price_version: String,
  input_price input_price: Int,
  output_price output_price: Int,
  max_output_tokens max_output_tokens: Int,
) -> Result(Route, Invalid) {
  domain.route(
    name:,
    price_version:,
    input_price:,
    output_price:,
    max_output_tokens:,
  )
  |> result.map_error(fn(invalid) { Invalid(invalid.field) })
}

/// The same route for a model that sees images, each of at most so many tokens.
pub fn seeing(route: Route, image_tokens: Int) -> Result(Route, Invalid) {
  domain.seeing(route, image_tokens)
  |> result.map_error(fn(invalid) { Invalid(invalid.field) })
}

/// The same route with the prices of the prompt cache of its provider. Without
/// it a cached token costs as much as any other. `hints` marks the parts of a
/// request that the provider should keep.
pub fn caching(
  route: Route,
  cached_input_price cached_input_price: Int,
  cache_write_price cache_write_price: Int,
  hints hints: Bool,
) -> Result(Route, Invalid) {
  domain.caching(route, cached_input_price:, cache_write_price:, hints:)
  |> result.map_error(fn(invalid) { Invalid(invalid.field) })
}

/// Every reservation is at least this price.
pub const smallest_request_micro = domain.smallest_request_micro

pub const cacheable = domain.cacheable

pub const scoped = domain.scoped

pub const request_digest = domain.request_digest

pub const max_output_tokens = domain.max_output_tokens

/// The most that a request with this input can cost: what it reserves.
pub const maximum_micro = domain.maximum_micro

/// 0 when the model sees no images.
pub const image_tokens = domain.image_tokens

/// What the provider calls the model of the route.
pub const name = domain.name

/// The meter over the budgets of the usage module.
pub const meter = usage_adapter.meter

/// The meter that also asks, under one lock with the reservation, whether the
/// turn may still spend.
pub const guarded_meter = usage_adapter.guarded_meter

/// For a lock of `guarded_meter`: the turn may not spend, and the code of the
/// reason.
pub const admission_denied = ports.AdmissionDenied

/// For a lock of `guarded_meter`: the outcome may be unknown.
pub const meter_unavailable = ports.MeterUnavailable

/// For a lock of `guarded_meter`: a defect, with details for the log.
pub const meter_refused = ports.MeterRefused

/// Whether the answer of this request id is saved. The text is not read.
pub const has_answer = find_answer_postgres.has_answer

/// The provider's token count of the input of one request of `model`, with the
/// bytes of that input; any attempt of the request counts.
pub fn last_input(
  db: pog.Connection,
  request_id: String,
  model: String,
) -> Result(Option(#(Int, Int)), storage.Failure) {
  let ids = list.map([1, 2, 3, 4, 5, 6, 7, 8], series.attempt_id(request_id, _))
  find_answer_postgres.last_input(db, ids, model)
}

/// The saved answers, in the database of the hub.
pub fn postgres(db: pog.Connection) -> Answers {
  ports.Answers(
    find: fn(request_id) { find_answer_postgres.find(db, request_id) },
    save: fn(request_id, saved) {
      save_answer_postgres.save(db, request_id, saved)
    },
  )
}

/// The adapter sends `max_output_tokens` and does not retry by itself: a
/// second send under a new key could pay twice.
pub fn provider(send: fn(Request) -> Result(Answer, Interrupted)) -> Provider {
  ports.Provider(send: fn(request) {
    case
      send(Request(
        request_id: request.request_id,
        route: request.route,
        input: input.text(request.input),
        max_output_tokens: request.max_output_tokens,
        cache_hints: request.cache_hints,
        show: request.show,
      ))
    {
      Ok(answer) ->
        Ok(domain.Answer(
          model: answer.model,
          output: answer.output,
          input_tokens: answer.input_tokens,
          output_tokens: answer.output_tokens,
          cache: domain.cache(
            answer.input_tokens,
            read_tokens: answer.cached_input_tokens,
            write_tokens: answer.cache_write_tokens,
          ),
        ))
      Error(Interrupted(failure:)) ->
        Error(ports.Interrupted(failure: failure_to_domain(failure)))
    }
  })
}

pub fn failure_to_domain(failure: Failure) -> domain.Failure {
  case failure {
    NotConnected -> domain.NotConnected
    Refused(status:, wait:) ->
      domain.Refused(status:, wait: wait_to_domain(wait))
    Lost(code:) -> domain.Lost(code:)
    Unusable(code:) -> domain.Unusable(code:)
  }
}

fn wait_to_domain(wait: Wait) -> domain.Wait {
  case wait {
    NotAsked -> domain.NotAsked
    AskedMs(ms) -> domain.AskedMs(ms)
    Unreadable -> domain.Unreadable
  }
}

/// A server that writes down recordings, and its price per minute. Built by
/// `openai_transcriber` or `transcriber`.
pub type Transcriber =
  transcribe_handler.Transcriber

/// The longest recording that is taken: five minutes.
pub const recording_byte_limit = transcribe_handler.byte_limit

/// The text of a recording and what it cost.
pub type Transcript {
  Transcript(text: String, billing: Billing)
}

/// Why there is no text.
pub type NotTranscribed {
  /// Neither a WAV file of 16 000 samples a second, mono, 16 bits, nor Opus.
  NotARecording
  RecordingTooLong
  /// Nothing was sent.
  NotPaid(Refusal)
  /// It may have been paid; the price stays counted.
  NoTranscript(code: String)
}

/// Writes down one recording: reserve, send once, settle. Every call with a new
/// `request_id` pays; neither the recording nor the text is kept, so there is
/// no replay.
pub fn transcribe(
  meter: Meter,
  transcriber: Transcriber,
  request_id request_id: String,
  turn_id turn_id: String,
  account account: String,
  period period: String,
  recording recording: BitArray,
) -> Result(Transcript, NotTranscribed) {
  let command =
    transcribe_handler.Command(
      request_id:,
      turn_id:,
      account:,
      period:,
      recording:,
    )
  case transcribe_handler.handle(meter, transcriber, command) {
    Ok(transcribe_handler.Heard(text:, cost_micro:, unsettled:)) -> {
      let billing = case unsettled {
        None -> Charged(cost_micro:)
        Some(error) ->
          Held(
            maximum_micro: cost_micro,
            reason: NotRecorded(detail: string.inspect(error)),
          )
      }
      Ok(Transcript(text:, billing:))
    }
    Error(transcribe_handler.NotARecording) -> Error(NotARecording)
    Error(transcribe_handler.TooLong) -> Error(RecordingTooLong)
    Error(transcribe_handler.Unpaid(error)) ->
      Error(NotPaid(handler_refusal_to_public(handler.meter_refusal(error))))
    Error(transcribe_handler.NoText(code:)) -> Error(NoTranscript(code:))
  }
}

/// A transcriber behind an OpenAI-compatible URL: `url` goes up to the version,
/// `minute_price` is in microdollars.
pub fn openai_transcriber(
  url url: String,
  key key: String,
  model model: String,
  price_version price_version: String,
  minute_price minute_price: Int,
  timeout_ms timeout_ms: Int,
) -> Result(Transcriber, Invalid) {
  use send <- result.try(
    transcribe_openai.sender(url:, key:, model:, timeout_ms:)
    |> result.map_error(fn(invalid) { Invalid(outbound.field(invalid)) }),
  )
  transcribe_handler.priced(model, price_version, minute_price, send)
  |> result.map_error(fn(invalid) { Invalid(invalid.field) })
}

/// A transcriber with a `send` of its own, for tests.
pub fn transcriber(
  model model: String,
  price_version price_version: String,
  minute_price minute_price: Int,
  send send: fn(BitArray) -> Result(String, Interrupted),
) -> Result(Transcriber, Invalid) {
  transcribe_handler.priced(model, price_version, minute_price, fn(recording) {
    send(recording)
    |> result.map_error(fn(interrupted) {
      ports.Interrupted(failure: failure_to_domain(interrupted.failure))
    })
  })
  |> result.map_error(fn(invalid) { Invalid(invalid.field) })
}

/// How often and how long a refused request may be sent again: at most
/// `max_attempts` (1..3) sends, the first pause `first_pause_ms` and every next
/// one twice longer, one send taking `send_ms`, all of them inside `window_ms`
/// counted from the first send.
pub fn retry_policy(
  max_attempts max_attempts: Int,
  first_pause_ms first_pause_ms: Int,
  send_ms send_ms: Int,
  window_ms window_ms: Int,
) -> Result(Policy, Invalid) {
  retry.policy(max_attempts:, first_pause_ms:, send_ms:, window_ms:)
  |> result.map_error(fn(invalid) { Invalid(invalid.field) })
}

/// The real clock and the real sleep. Tests pass a fake timer to `complete`.
pub const timer = timer_adapter.timer

pub const map_output = ports.map_output

/// A provider behind an OpenAI-compatible URL, the only one in production
/// (ADR-0042). Its output is `{"content":"…","reasoning":"…",
/// "tool_calls":[{"id":"…","name":"…","arguments":"…"}],"cut":false}`. `cut`
/// is true when the output limit ended the reply; an answer saved before has no
/// such field. A dot in a tool name travels as `_`. `effort`, such as `low`, is
/// sent as `reasoning_effort`; `""` leaves that to the model.
pub fn openai_provider(
  url url: String,
  key key: String,
  timeout_ms timeout_ms: Int,
  effort effort: String,
) -> Result(Provider, Invalid) {
  openai.endpoint(url:, key:, timeout_ms:, effort:)
  |> result.map(openai.provider)
  |> result.map_error(fn(invalid) { Invalid(outbound.field(invalid)) })
}

/// The provider is called once per attempt: a temporary failure may be
/// followed by another send under the next request id, at most
/// `policy.max_attempts` sends. The answer of every attempt is saved before
/// it is settled; a replay of the caller's request id gets its saved answer.
/// A repeat of an unsettled send with no saved answer that is older than
/// `send_ms + 5000` goes on under the next id with its own reservation; the
/// abandoned one keeps its maximum counted and takes none of `max_attempts`.
/// `go_on` is asked after the pause, before every repeated send; `False` ends
/// the series with nothing more reserved or sent.
/// `show` gets the text of an answer while the model writes it, with the request
/// id of the attempt: the parts of two attempts never belong to one text. A
/// replay of a saved answer shows nothing.
/// `image` gives an image of this turn and of no other. It is asked before money
/// is reserved.
/// Every refusal except `OutcomeUnknown` means this call did not send the last
/// attempt.
pub fn complete(
  meter: Meter,
  answers: Answers,
  provider: Provider,
  policy: Policy,
  timer: Timer,
  allowed_route: Route,
  request_id request_id: String,
  turn_id turn_id: String,
  account account: String,
  period period: String,
  route route: String,
  input input: String,
  image image: ImageSource,
  turn_limit_micro turn_limit_micro: Int,
  turn_request_limit turn_request_limit: Int,
  show show: Option(fn(String, String) -> Result(Nil, NotShown)),
  go_on go_on: fn() -> Bool,
) -> Result(Completion, Refusal) {
  handler.handle(
    meter,
    answers,
    provider,
    policy,
    timer,
    allowed_route,
    handler.Command(
      request_id: request_id,
      turn_id: turn_id,
      account: account,
      period: period,
      route: route,
      input: input,
      image:,
      turn_limit_micro: turn_limit_micro,
      turn_request_limit: turn_request_limit,
      show:,
    ),
    go_on:,
  )
  |> result.map(handler_completion_to_public)
  |> result.map_error(handler_refusal_to_public)
}

fn handler_completion_to_public(completion: handler.Completion) -> Completion {
  Completion(
    model: completion.model,
    output: completion.output,
    billing: billing_to_public(completion.billing),
    save_failure: completion.save_failure,
    retries: completion.retries,
  )
}

fn billing_to_public(billing: billing.Billing) -> Billing {
  case billing {
    billing.Charged(cost_micro:) -> Charged(cost_micro:)
    billing.Held(maximum_micro:, reason:) ->
      Held(maximum_micro:, reason: hold_reason_to_public(reason))
  }
}

fn hold_reason_to_public(reason: billing.HoldReason) -> HoldReason {
  case reason {
    billing.NoUsage -> NoUsage
    billing.NotRecorded(detail:) -> NotRecorded(detail:)
  }
}

fn handler_refusal_to_public(refusal: handler.Refusal) -> Refusal {
  case refusal {
    handler.AdmissionDenied(code) -> AdmissionDenied(code)
    handler.RouteNotAllowed -> RouteNotAllowed
    handler.InvalidInput -> InvalidInput
    handler.ImagesNotAllowed -> ImagesNotAllowed
    handler.UnknownImage -> UnknownImage
    handler.ImagesUnavailable(detail:) -> ImagesUnavailable(detail:)
    handler.BudgetExhausted -> BudgetExhausted
    handler.PersonLimitReached -> PersonLimitReached
    handler.TeamLimitReached -> TeamLimitReached
    handler.KeyLimitReached -> KeyLimitReached
    handler.TurnLimitReached -> TurnLimitReached
    handler.TurnRequestsExhausted -> TurnRequestsExhausted
    handler.RequestIdReused -> RequestIdReused
    handler.AlreadyRequested -> AlreadyRequested
    handler.AlreadyReleased -> AlreadyReleased
    handler.MeterUnavailable -> MeterUnavailable
    handler.MeterRefused(detail:) -> MeterRefused(detail:)
    handler.AnswersUnavailable(detail:) -> AnswersUnavailable(detail:)
    handler.OutcomeUnknown(code:, retries:) -> OutcomeUnknown(code:, retries:)
  }
}
