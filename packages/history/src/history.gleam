//// The full history never changes. The model works with a copy made from it.

import gleam/dict.{type Dict}
import gleam/list
import gleam/option.{type Option}
import gleam/result
import history/authorship
import history/domain
import history/erase/sql as erase_sql
import history/planner
import history/ports
import history/prepare_context/handler as prepare
import history/read_history/handler as read
import history/read_history/postgres as read_postgres
import history/read_result/handler as read_result
import history/read_result/postgres as result_postgres
import history/record_event/handler as record
import history/record_event/postgres as record_postgres
import history/show_text/handler as show_text
import history/show_text/postgres as show_postgres
import history/size
import pog
import storage

/// Its functions are for this module; other packages only pass it on.
pub type HistoryStore =
  ports.HistoryStore

/// `arguments` is JSON text as the model wrote it.
pub type ToolCall {
  ToolCall(id: String, name: String, arguments: String)
}

/// One message of the turn, in full.
pub type Message {
  System(text: String)
  User(text: String)
  /// Return reasoning on the next request; "" means absent.
  ModelReply(text: String, reasoning: String, tool_calls: List(ToolCall))
  /// `image` names an image that the result shows.
  ToolResult(call_id: String, content: String, image: Option(String))
}

/// One change of the working copy. `result` is the number of a tool result.
pub type Checkpoint {
  /// Replace messages after the opening through `through`.
  Summarized(through: Int, summary: String)
  ResultRemoved(result: Int)
  /// Only the beginning and the end stay, together at most `bytes`.
  ResultShortened(result: Int, bytes: Int)
  ResultRetold(result: Int, text: String)
}

/// One line of the history.
pub type Event {
  Said(Message)
  Compacted(Checkpoint)
  /// Invisible to the model. Without a result the outcome is unknown.
  CallStarted(call_id: String)
  /// The started call did nothing: it waits for a person and may start again.
  CallHeld(call_id: String)
}

/// An event and its number within the turn.
pub type Recorded {
  Recorded(sequence: Int, event: Event)
}

/// The events of one `record_batch`. `replay` is the text that was recorded
/// with them.
pub type Batch {
  Batch(replay: String, events: List(Event))
}

/// The number of the event within its turn.
pub type Receipt {
  Added(sequence: Int)
  /// The same request came again. Nothing was written.
  AlreadyThere(sequence: Int)
}

/// What the next model request is, or what has to happen before it.
pub type Context {
  Ready(messages: List(Message), tokens: Int)
  /// Summarise within `summary_tokens`, store at most `summary_bytes`
  /// escaped JSON bytes through the cut, then plan again.
  Summarize(
    through: Int,
    source: List(Message),
    summary_tokens: Int,
    summary_bytes: Int,
  )
  /// What must stay is larger than the limit. Send nothing.
  TooLarge(tokens: Int, limit: Int)
}

/// A part of a tool result, in whole characters, so it may be a few bytes
/// shorter than asked.
pub type Part {
  /// `next` is the offset of the part after this one.
  Part(content: String, next: Option(Int), total_bytes: Int)
}

/// A piece of the text of a reply, numbered within its turn from 1.
pub type TextPart {
  TextPart(number: Int, text: String)
}

/// Why nothing was written or read. After `TryAgain` repeat with the same
/// request key.
pub type Refusal {
  InvalidTurnId
  InvalidRequestKey
  InvalidToolCall
  EmptySummary
  InvalidNumber
  EventTooLarge(limit: Int)
  EmptyText
  NullCharacter
  RequestKeyReused
  /// The last reply still waits for a tool result.
  CallsOpen
  /// No open call has this id: it was never made, or it has a result.
  UnknownCall
  /// The call has started, so it may have run: it must not start again.
  CallStartedBefore
  CallNotStarted
  /// Splits a call, hides unanswered input or covers nothing new.
  UnsafeCut
  UnknownResult
  TryAgain
  Failed(detail: String)
}

/// Each `record_event` is a transaction of its own.
pub fn postgres(db: pog.Connection) -> HistoryStore {
  ports.HistoryStore(
    record: record_postgres.record(db, _),
    read: read_postgres.read(db, _),
    find: fn(turn_id, sequence) { result_postgres.find(db, turn_id, sequence) },
    text_parts: fn(turn_id, from, to) {
      show_postgres.read(db, turn_id, from, to)
    },
  )
}

/// Caller must check write access.
pub fn record_event(
  store: HistoryStore,
  turn_id turn_id: String,
  request_key request_key: String,
  event event: Event,
) -> Result(Receipt, Refusal) {
  let command =
    record.Command(turn_id:, request_key:, event: event_to_domain(event))
  case record.handle(store, command) {
    Ok(ports.Added(sequence:)) -> Ok(Added(sequence))
    Ok(ports.AlreadyThere(sequence:)) -> Ok(AlreadyThere(sequence))
    Error(refusal) -> Error(not_recorded(refusal))
  }
}

/// A committed batch always has a first event, including a one-result edit.
pub const has_batch = record_postgres.has_batch

/// Whether `record_batch` wrote its events. An empty list is `Replayed` too.
pub type WriteResult {
  Written
  Replayed
}

/// In order. The caller must roll back on error. A repeat must match entirely.
pub fn record_batch(
  tx: pog.Connection,
  turn_id turn_id: String,
  request_key request_key: String,
  events events: List(Event),
  replay replay: Option(String),
) -> Result(WriteResult, Refusal) {
  let append = record_postgres.append_all(tx, turn_id, _)
  let events = list.map(events, event_to_domain)
  record.handle_all(append, turn_id, request_key, events, replay)
  |> result.map(fn(receipts) {
    case receipts {
      [ports.Added(_), ..] -> Written
      _ -> Replayed
    }
  })
  |> result.map_error(not_recorded)
}

fn not_recorded(refusal: record.Refusal) -> Refusal {
  case refusal {
    record.Rejected(invalid) -> rejected(invalid)
    record.Refused(refusal) -> refused(refusal)
    record.TryAgain -> TryAgain
    record.Failed(detail:) -> Failed(detail)
  }
}

/// How many replies of the model the turn has.
pub const reply_count = read_postgres.reply_count

/// When each event was recorded, by its number. An unknown turn has none.
pub const event_times = read_postgres.event_times

/// By turn id the tool of the first call of the last reply that has no result
/// yet. A turn without such a call is not in it.
pub fn open_tools(
  db: pog.Connection,
  turn_ids: List(String),
) -> Result(Dict(String, String), Refusal) {
  read_postgres.open_tools(db, turn_ids)
  |> result.map_error(fn(error) {
    case error {
      ports.StoreUnavailable -> TryAgain
      ports.StoreDefect(detail) -> Failed(detail)
      ports.StoreRefused(reason) -> refused(reason)
    }
  })
}

/// Every event in order, checkpoints included. An unknown turn has none.
pub fn read_history(
  store: HistoryStore,
  turn_id turn_id: String,
) -> Result(List(Recorded), Refusal) {
  let rows = read.handle(store, turn_id:) |> result.map_error(not_read)
  use rows <- result.map(rows)
  list.map(rows, fn(row) {
    Recorded(row.sequence, domain_event_to_public(row.event))
  })
}

/// Journal events including checkpoints, paired with the replay facts
/// recorded by their own batch, if any.
pub fn read_reported(
  db: pog.Connection,
  turn_id: String,
) -> Result(List(#(Recorded, Option(String))), Refusal) {
  use rows <- result.map(
    read.fetch(read_postgres.reported(db, _), turn_id)
    |> result.map_error(not_read),
  )
  list.map(rows, fn(pair) {
    #(Recorded(pair.0.sequence, domain_event_to_public(pair.0.event)), pair.1)
  })
}

/// Why a journal boundary cannot be used as a complete model input.
pub type SnapshotError {
  InvalidSnapshotLimits
  SnapshotCallsOpen
  SnapshotNeedsSummary
  SnapshotTooLarge(tokens: Int, limit: Int)
}

/// Reconstruct the request at a journal boundary, with the edits known then.
pub fn snapshot(
  rows: List(Recorded),
  summary: Option(String),
  said: List(String),
  exchanges: List(#(Int, List(String), String)),
  input_tokens: Int,
  result_bytes: Int,
  image_tokens: Int,
  density: Option(Density),
) -> Result(#(List(Message), Int), SnapshotError) {
  let limits =
    planner.Limits(
      input_tokens:,
      result_bytes:,
      image_tokens:,
      full_tokens: input_tokens,
      density: option.map(density, measured),
    )
  use _ <- result.try(
    planner.check(limits) |> result.replace_error(InvalidSnapshotLimits),
  )
  let events =
    list.map(rows, fn(row) {
      domain.Recorded(row.sequence, event_to_domain(row.event))
    })
  case domain.open_calls(events) {
    [] ->
      case planner.plan_session(events, limits, summary, said, exchanges) {
        planner.Fits(messages, tokens) ->
          Ok(#(list.map(messages, domain_message_to_public), tokens))
        planner.Summarize(..) -> Error(SnapshotNeedsSummary)
        planner.TooLarge(tokens:, limit:) ->
          Error(SnapshotTooLarge(tokens, limit))
      }
    [_, ..] -> Error(SnapshotCallsOpen)
  }
}

/// The history as the batches that were recorded, for a replay.
pub fn read_batches(
  db: pog.Connection,
  turn_id turn_id: String,
) -> Result(List(Batch), Refusal) {
  let batches = read.batches(read_postgres.members(db, _), turn_id)
  use batches <- result.map(result.map_error(batches, not_read))
  list.map(batches, fn(batch) {
    Batch(batch.replay, list.map(batch.events, domain_event_to_public))
  })
}

/// The replay input of the first batch, if there is one.
pub fn opening(
  db: pog.Connection,
  turn_id turn_id: String,
) -> Result(Option(String), Refusal) {
  result.map_error(read.fetch(read_postgres.opening(db, _), turn_id), not_read)
}

fn not_read(refusal: read.Refusal) -> Refusal {
  case refusal {
    read.Rejected(invalid) -> rejected(invalid)
    read.TryAgain -> TryAgain
    read.Failed(detail:) -> Failed(detail)
  }
}

/// The most bytes that a summary may take, whatever the context has room for.
pub const summary_bytes_limit = planner.summary_bytes_limit

/// The start of the message that sends a goal back to work. The planner does
/// not count such a message as one of the person.
pub const goal_notice_opening = authorship.goal_notice_opening

/// What a message ends its own words with before what another program sent.
pub const outside_data_opening = authorship.outside_data_opening

/// The part of a message that its person wrote.
pub fn own_words(text: String) -> String {
  authorship.own_words(text)
}

/// The notice about a reply that the output limit cut.
pub const cut_reply_notice = authorship.cut_reply_notice

/// JSON bytes without quotes, also used for `summary_bytes`.
pub const escaped_bytes = size.escaped_bytes

/// The provider's token count of one request and the bytes of its input.
pub type Density {
  Density(tokens: Int, bytes: Int)
}

/// The tokens of `bytes` of input that the provider has already seen, such as
/// the tools. Without a measurement every byte counts as a token.
pub fn weigh(bytes: Int, density: Option(Density)) -> Int {
  size.weigh(bytes, option.map(density, measured))
}

fn measured(density: Density) -> size.Density {
  size.Density(tokens: density.tokens, bytes: density.bytes)
}

/// Input excludes tools and output. Results over `result_bytes` are shortened.
/// An image counts `image_tokens`; with 0 the model sees none.
/// Negative cuts name session messages; positive cuts stay turn-local.
pub fn prepare_context(
  store: HistoryStore,
  turn_id turn_id: String,
  summary summary: Option(String),
  said said: List(String),
  exchanges exchanges: List(#(Int, List(String), String)),
  input_tokens input_tokens: Int,
  full_tokens full_tokens: Int,
  result_bytes result_bytes: Int,
  image_tokens image_tokens: Int,
  density density: Option(Density),
) -> Result(Context, Refusal) {
  let limits =
    planner.Limits(
      input_tokens:,
      result_bytes:,
      image_tokens:,
      full_tokens:,
      density: option.map(density, measured),
    )
  let command = prepare.Command(turn_id:, limits:, summary:, said:, exchanges:)
  case prepare.handle(store, command) {
    Ok(planner.Fits(messages:, tokens:)) ->
      Ok(Ready(list.map(messages, domain_message_to_public), tokens))
    Ok(planner.Summarize(through:, source:, summary_tokens:, summary_bytes:)) ->
      Ok(Summarize(
        through,
        list.map(source, domain_message_to_public),
        summary_tokens,
        summary_bytes,
      ))
    Ok(planner.TooLarge(tokens:, limit:)) -> Ok(TooLarge(tokens, limit))
    Error(prepare.Rejected(invalid)) -> Error(rejected(invalid))
    Error(prepare.CallsOpen) -> Error(CallsOpen)
    Error(prepare.TryAgain) -> Error(TryAgain)
    Error(prepare.Failed(detail:)) -> Error(Failed(detail))
  }
}

/// One part of a tool result in full, also when the working copy holds only an
/// excerpt. `result` is the number of its event, `offset` 0 or the `next` of an
/// earlier part, and `bytes` 4 or more.
pub fn read_result(
  store: HistoryStore,
  turn_id turn_id: String,
  result result: Int,
  offset offset: Int,
  bytes bytes: Int,
) -> Result(Part, Refusal) {
  let command = read_result.Command(turn_id:, result:, offset:, bytes:)
  case read_result.handle(store, command) {
    Ok(part) -> Ok(Part(part.content, part.next, part.total_bytes))
    Error(read_result.Rejected(invalid)) -> Error(rejected(invalid))
    Error(read_result.UnknownResult) -> Error(UnknownResult)
    Error(read_result.TryAgain) -> Error(TryAgain)
    Error(read_result.Failed(detail:)) -> Error(Failed(detail))
  }
}

/// Caller locks the turn and rolls back on error.
pub fn add_text_part(
  tx: pog.Connection,
  turn_id turn_id: String,
  text text: String,
) -> Result(Int, Refusal) {
  show_text.add(
    fn(turn_id, text) { show_postgres.append(tx, turn_id, text) },
    turn_id:,
    text:,
  )
  |> result.map_error(text_refused)
}

/// Inclusive range; deleted temporary parts are absent.
pub fn text_parts(
  store: HistoryStore,
  turn_id turn_id: String,
  from from: Int,
  to to: Int,
) -> Result(List(TextPart), Refusal) {
  show_text.read(store, turn_id:, from:, to:)
  |> result.map(list.map(_, fn(part) { TextPart(part.number, part.text) }))
  |> result.map_error(text_refused)
}

fn text_refused(refusal: show_text.Refusal) -> Refusal {
  case refusal {
    show_text.Rejected(invalid) -> rejected(invalid)
    show_text.TryAgain -> TryAgain
    show_text.Failed(detail:) -> Failed(detail)
  }
}

fn event_to_domain(event: Event) -> domain.Event {
  case event {
    Said(System(text)) -> domain.Said(domain.System(text))
    Said(User(text)) -> domain.Said(domain.User(text))
    Said(ModelReply(text:, reasoning:, tool_calls:)) ->
      domain.Said(domain.ModelReply(
        text:,
        reasoning:,
        tool_calls: list.map(tool_calls, fn(call) {
          domain.ToolCall(call.id, call.name, call.arguments)
        }),
      ))
    Said(ToolResult(call_id:, content:, image:)) ->
      domain.Said(domain.ToolResult(call_id:, content:, image:))
    Compacted(Summarized(through:, summary:)) ->
      domain.Compacted(domain.Summarized(through:, summary:))
    Compacted(ResultRemoved(result:)) ->
      domain.Compacted(domain.ResultRemoved(result:))
    Compacted(ResultShortened(result:, bytes:)) ->
      domain.Compacted(domain.ResultShortened(result:, bytes:))
    Compacted(ResultRetold(result:, text:)) ->
      domain.Compacted(domain.ResultRetold(result:, text:))
    CallStarted(call_id:) -> domain.CallStarted(call_id:)
    CallHeld(call_id:) -> domain.CallHeld(call_id:)
  }
}

fn domain_event_to_public(event: domain.Event) -> Event {
  case event {
    domain.Said(message) -> Said(domain_message_to_public(message))
    domain.Compacted(domain.Summarized(through:, summary:)) ->
      Compacted(Summarized(through:, summary:))
    domain.Compacted(domain.ResultRemoved(result:)) ->
      Compacted(ResultRemoved(result:))
    domain.Compacted(domain.ResultShortened(result:, bytes:)) ->
      Compacted(ResultShortened(result:, bytes:))
    domain.Compacted(domain.ResultRetold(result:, text:)) ->
      Compacted(ResultRetold(result:, text:))
    domain.CallStarted(call_id:) -> CallStarted(call_id:)
    domain.CallHeld(call_id:) -> CallHeld(call_id:)
  }
}

fn domain_message_to_public(message: domain.Message) -> Message {
  case message {
    domain.System(text) -> System(text)
    domain.User(text) -> User(text)
    domain.ModelReply(text:, reasoning:, tool_calls:) ->
      ModelReply(text, reasoning, list.map(tool_calls, domain_call_to_public))
    domain.ToolResult(call_id:, content:, image:) ->
      ToolResult(call_id:, content:, image:)
  }
}

fn domain_call_to_public(call: domain.ToolCall) -> ToolCall {
  ToolCall(call.id, call.name, call.arguments)
}

fn rejected(invalid: domain.Invalid) -> Refusal {
  case invalid {
    domain.InvalidTurnId -> InvalidTurnId
    domain.InvalidRequestKey -> InvalidRequestKey
    domain.InvalidToolCall -> InvalidToolCall
    domain.EmptySummary -> EmptySummary
    domain.InvalidNumber -> InvalidNumber
    domain.EventTooLarge(limit:) -> EventTooLarge(limit)
    domain.EmptyText -> EmptyText
    domain.NullCharacter -> NullCharacter
  }
}

fn refused(refusal: domain.Refusal) -> Refusal {
  case refusal {
    domain.RequestKeyReused -> RequestKeyReused
    domain.CallsOpen -> CallsOpen
    domain.UnknownCall -> UnknownCall
    domain.CallStartedBefore -> CallStartedBefore
    domain.CallNotStarted -> CallNotStarted
    domain.UnsafeCut -> UnsafeCut
    domain.UnknownResult -> UnknownResult
  }
}

/// Deletes the journals of these turns with every text in them (ADR-0103).
pub fn erase(
  tx: pog.Connection,
  turn_ids: List(String),
) -> Result(Nil, storage.Failure) {
  erase_sql.erase_journals(tx, turn_ids)
  |> result.replace(Nil)
  |> result.map_error(storage.failure)
}
