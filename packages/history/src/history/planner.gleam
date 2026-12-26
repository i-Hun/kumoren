//// Decides whether the working copy fits the model and what to summarise when
//// it does not. Pure: it neither calls a model nor stores anything.

import gleam/bool
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import history/domain.{
  type Message, type Recorded, ModelReply, System, ToolResult, User,
}
import history/size
import history/verbatim
import history/weights
import history/working_copy.{type Line, Line}

/// What the model of this turn can take.
pub type Limits {
  Limits(
    /// What the model accepts, without the tools and the room for its answer.
    input_tokens: Int,
    /// A tool result longer than this is shortened in the working copy.
    result_bytes: Int,
    /// The most tokens of one image, 0 when the model sees none. Then no
    /// message of the copy names an image.
    image_tokens: Int,
    /// The input of the model, when `input_tokens` is a smaller limit that
    /// asks for a summary early. What the person wrote is sized by this one.
    full_tokens: Int,
    /// The provider's count for the last request. What was in it is counted
    /// in its tokens; what was not sent yet stays at one token per byte.
    density: Option(size.Density),
  )
}

/// The next request, or the summary that has to come before it.
pub type Plan {
  Fits(messages: List(Message), tokens: Int)
  /// Summarise `source` within `summary_tokens`, record the text, at most
  /// `summary_bytes` bytes of it in the JSON message (the escapes count),
  /// through `through`, then plan again. The source names no image: the model
  /// retells what it wrote about one, and may look again.
  Summarize(
    through: Int,
    source: List(Message),
    summary_tokens: Int,
    summary_bytes: Int,
  )
  /// What must stay is larger than the limit. No request may be sent.
  /// `tokens` is the smallest context a summary could lead to, or the whole
  /// copy when no summary fits into one request or would not make it smaller.
  TooLarge(tokens: Int, limit: Int)
}

/// Share of the limit given to the summary message in the working copy.
const summary_share = 8

/// The summary text is one event, and an event holds at most a million bytes.
pub const summary_bytes_limit = 500_000

/// English text takes about four bytes per token. The model is asked for this
/// many tokens when its text may take `summary_bytes` bytes.
const summary_bytes_per_token = 4

/// A summary of this many bytes is one token: less cannot hold a summary.
const summary_floor_bytes = 4

/// Room for the instruction that asks for the summary: it is not a part of the
/// history, and the request has to fit the same limit. A sixteenth of the
/// limit, and no more than the instruction itself takes.
const instruction_share = 16

const instruction_limit = 320

const tail_limit = 20_000

/// Room kept in the request for the instruction that asks for the summary.
pub fn instruction_tokens(limit: Int) -> Int {
  int.min(limit / instruction_share, instruction_limit)
}

/// Whether anything could ever fit into these limits.
pub fn check(limits: Limits) -> Result(Nil, domain.Invalid) {
  // Below eight tokens neither a message nor a summary has room.
  case
    limits.input_tokens >= 8
    && limits.result_bytes > 0
    && limits.image_tokens >= 0
  {
    True -> Ok(Nil)
    False -> Error(domain.InvalidNumber)
  }
}

/// Compare positions in the copy, but report the signed id in the request key.
type Cut {
  Cut(position: Int, through: Int)
}

type Offer {
  Offer(
    through: Cut,
    /// The tokens after the cut.
    tail: Int,
    /// The tokens that the summary takes out of the copy.
    removed: Int,
    /// Bytes a summary may take in the JSON message so that the working
    /// copy fits the limit.
    room: Int,
    /// Bytes a summary may take so that the request for it fits the limit.
    request: Int,
    /// The share of the limit the summary may take at most.
    share: Int,
  )
}

/// The plan of a turn without earlier exchanges.
pub fn plan(events: List(Recorded), limits: Limits) -> Plan {
  plan_session(events, limits, None, [], [])
}

/// Keep the two kinds of summary independent: a session cut can never
/// contain a partial reply, a tool result or the current task. The engine
/// echoes the cut and uses it as part of its request key. `said` is what the
/// person wrote in the exchanges that the session summary already covers.
pub fn plan_session(
  events: List(Recorded),
  limits: Limits,
  summary: Option(String),
  said: List(String),
  exchanges: List(#(Int, List(String), String)),
) -> Plan {
  let limit = limits.input_tokens
  let copy = working_copy.project(events, limits.result_bytes)
  let copy = case limits.image_tokens {
    0 ->
      working_copy.WorkingCopy(
        ..copy,
        rest: list.map(copy.rest, working_copy.without_image),
      )
    _ -> copy
  }
  let weight = weights.for_request(events, exchanges, limits.density)
  let opening = weights.tokens(copy.opening, limits.image_tokens, weight.turn)
  let attempt = plan_copy(
    events,
    limits,
    copy,
    summary,
    said,
    exchanges,
    weight,
    opening,
    _,
  )
  // What the person wrote gives way before the turn has to end for its size.
  case attempt(verbatim.budget(limits.full_tokens, opening)) {
    // Under a smaller limit the caller plans again with the whole input.
    TooLarge(..) if limit >= limits.full_tokens -> attempt(0)
    Fits(..) as plan | Summarize(..) as plan | TooLarge(..) as plan -> plan
  }
}

/// A summary replaces replies and results. The newest messages of the person
/// that take at most `budget` tokens stay beside it as they are.
fn plan_copy(
  events: List(Recorded),
  limits: Limits,
  copy: working_copy.WorkingCopy,
  summary: Option(String),
  said: List(String),
  exchanges: List(#(Int, List(String), String)),
  weight: weights.Weights,
  opening: Int,
  budget: Int,
) -> Plan {
  let limit = limits.input_tokens
  let past_tokens = weights.tokens(_, limits.image_tokens, weight.past)
  let turn_tokens = weights.tokens(_, limits.image_tokens, weight.turn)
  let pairs = working_copy.exchanges(exchanges)
  let earlier =
    list.map(said, fn(text) { Line(0, User(text)) }) |> verbatim.by_person
  let words = working_copy.said(events) |> verbatim.by_person
  let #(kept_earlier, kept_words) =
    verbatim.split(
      earlier,
      verbatim.through(words, domain.summarized_through(events)),
      budget,
    )
  let copy =
    working_copy.WorkingCopy(..copy, rest: list.append(kept_words, copy.rest))
  let past = case summary {
    None -> pairs
    Some(text) ->
      list.flatten([kept_earlier, [weights.session_summary(text)], pairs])
  }
  let previous = past_tokens(past)
  let steps = turn_tokens(copy.rest)
  let fixed = opening + previous
  let total = fixed + steps
  use <- bool.lazy_guard(total <= limit, fn() {
    use <- bool.lazy_guard(past == [], fn() {
      Fits(working_copy.messages(copy), total)
    })
    let #(rules, task) =
      list.split_while(copy.opening, fn(line) {
        case line.message {
          System(_) -> True
          User(_) | ModelReply(..) | ToolResult(..) -> False
        }
      })
    let lines = list.flatten([rules, past, task, copy.rest])
    Fits(list.map(lines, fn(line) { line.message }), total)
  })
  let local = list.map(domain.safe_cuts(events), fn(id) { Cut(id, id) })
  let cuts =
    list.index_map(exchanges, fn(exchange, i) { Cut(i + 1, 0 - exchange.0) })
  let questions = verbatim.by_person(pairs)
  // The tokens of the messages that stay beside a summary through `cut`.
  let stays_past = fn(cut) {
    list.append(earlier, verbatim.through(questions, cut))
    |> verbatim.newest(budget)
    |> past_tokens
  }
  let stays_local = fn(cut) {
    verbatim.through(words, cut) |> verbatim.newest(budget) |> turn_tokens
  }
  let smallest =
    opening
    + minimum(past, cuts, previous, stays_past, past_tokens)
    + minimum(copy.rest, local, steps, stays_local, turn_tokens)
  use <- bool.guard(smallest > limit, TooLarge(smallest, limit))
  let none = working_copy.no_edits()
  let session =
    compact(
      past,
      cuts,
      opening + steps,
      previous,
      limit,
      stays_past,
      past_tokens,
      weight.past,
      none,
    )
  case session {
    Ok(#(cut, bytes)) -> summarize(past, none, cut, bytes)
    Error(NoCut) | Error(NothingFits) -> {
      use <- bool.guard(local == [], TooLarge(total, limit))
      let edits =
        working_copy.summary_edits(events, limits.result_bytes, size.estimate)
      let turn =
        compact(
          copy.rest,
          local,
          fixed,
          steps,
          limit,
          stays_local,
          turn_tokens,
          weight.turn,
          edits,
        )
      case turn {
        Ok(#(cut, bytes)) -> summarize(copy.rest, edits, cut, bytes)
        Error(NoCut) | Error(NothingFits) -> TooLarge(total, limit)
      }
    }
  }
}

fn summarize(
  lines: List(Line),
  edits: working_copy.SummaryEdits,
  cut: Cut,
  bytes: Int,
) -> Plan {
  Summarize(
    through: cut.through,
    source: working_copy.summary_source(lines, edits, cut.position),
    summary_tokens: bytes / summary_bytes_per_token,
    summary_bytes: bytes,
  )
}

fn minimum(
  lines: List(Line),
  cuts: List(Cut),
  size: Int,
  stays: fn(Int) -> Int,
  tokens: fn(List(Line)) -> Int,
) -> Int {
  case list.last(cuts) {
    Error(Nil) -> size
    Ok(Cut(cut, _)) ->
      int.min(
        size,
        size.estimate(User(working_copy.summary_prefix))
          + summary_floor_bytes
          + stays(cut)
          + tokens(after(lines, cut)),
      )
  }
}

/// Why no part of the lines can become a summary.
type NoSummary {
  /// There is no safe place to cut.
  NoCut
  /// No summary fits into its request and makes the copy smaller.
  NothingFits
}

fn compact(
  lines: List(Line),
  cuts: List(Cut),
  opening: Int,
  size: Int,
  limit: Int,
  stays: fn(Int) -> Int,
  tokens: fn(List(Line)) -> Int,
  weight: fn(Line) -> Int,
  edits: working_copy.SummaryEdits,
) -> Result(#(Cut, Int), NoSummary) {
  use <- bool.guard(cuts == [], Error(NoCut))
  // The summary message is the prefix, the text of the reserved size and the
  // room around the message.
  let prefix = size.estimate(User(working_copy.summary_prefix))
  let share = int.min(limit / summary_share, summary_bytes_limit)
  let instruction = instruction_tokens(limit)
  let #(offers, _, _, _, _) =
    list.fold(cuts, #([], lines, 0, 0, edits), fn(state, cut) {
      let #(offers, remaining, source, asked, edits) = state
      let position = cut.position
      let #(batch, remaining) =
        list.split_while(remaining, fn(line) { line.sequence <= position })
      let source = source + tokens(batch)
      let #(extra, edits) = working_copy.advance(edits, batch, position)
      let asked =
        list.fold(batch, asked + extra, fn(cost, line) { cost + weight(line) })
      let beside = stays(position)
      let tail = size - source
      let offer =
        Offer(
          through: cut,
          tail:,
          removed: source - beside,
          room: limit - opening - prefix - tail - beside,
          request: { limit - instruction - asked } * summary_bytes_per_token,
          share:,
        )
      #([offer, ..offers], remaining, source, asked, edits)
    })
  let offers = list.reverse(offers)
  let short_tail = int.min(limit / 4, tail_limit)
  // Prefer the earliest cut that leaves the tail short enough to stay as it
  // is and lets the summary fit both the request and the copy.
  case
    list.find(offers, fn(offer) {
      offer.tail <= short_tail && fits(offer) >= summary_floor_bytes
    })
  {
    Ok(offer) -> Ok(#(offer.through, fits(offer)))
    Error(Nil) ->
      // A step towards what fits: the summary must be smaller than what it
      // replaces, so every such round shrinks the copy and moves the edge
      // forward. What does not fit into one request is summarised in the next
      // round. The room for the copy is used when there is any, so the round
      // may end with a copy that fits.
      list.filter(offers, fn(offer) {
        let bytes = step(offer)
        offer.request >= summary_floor_bytes
        && bytes >= summary_floor_bytes
        && offer.removed > prefix + bytes
      })
      |> list.last
      |> result.map(fn(offer) { #(offer.through, step(offer)) })
      |> result.replace_error(NothingFits)
  }
}

/// The summary the copy has room for, within the share.
fn fits(offer: Offer) -> Int {
  int.min(offer.share, int.min(offer.room, offer.request))
}

/// A summary for a step that may still leave the copy over the limit: the
/// largest the request and the share allow, or less when the copy has room.
fn step(offer: Offer) -> Int {
  case offer.room >= summary_floor_bytes {
    True -> int.min(offer.share, int.min(offer.room, offer.request))
    False -> int.min(offer.share, offer.request)
  }
}

fn after(lines: List(Line), cut: Int) -> List(Line) {
  list.drop_while(lines, fn(line) { line.sequence <= cut })
}
