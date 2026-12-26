//// Behaviour of the slice with a fake store. No database needed.

import gleam/option.{None}
import gleam/string
import history/domain.{ModelReply, Said, ToolCall, ToolResult, User}
import history/planner.{Fits, Limits, Summarize, TooLarge}
import history/ports
import history/prepare_context/handler.{Command}
import history/support

const command = Command("turn", Limits(1000, 1000, 0, 1000, None), None, [], [])

pub fn the_context_fits_test() -> Nil {
  let events = support.numbered([Said(User("task"))])
  let assert Ok(Fits(messages: [User("task")], ..)) =
    handler.handle(support.holding(events), command)
  Nil
}

pub fn a_session_cut_follows_exchange_order_but_reports_the_original_sequence_test() -> Nil {
  let store = support.holding(support.numbered([Said(User("task"))]))
  let answer = string.repeat("x", 650)
  let first = #(7, ["first"], answer)
  let next = #(2, ["next"], answer)
  let assert Ok(Summarize(through:, source:, ..)) =
    handler.handle(store, Command(..command, exchanges: [first, next]))
  assert through == -7
  assert source == [User("first"), ModelReply(answer, "", [])]
}

pub fn an_overflow_is_an_outcome_test() -> Nil {
  let large = Said(User(string.repeat("x", 9000)))
  let assert Ok(TooLarge(limit: 1000, ..)) =
    handler.handle(support.holding(support.numbered([large])), command)
  let step = Said(ToolResult("a", string.repeat("x", 900), None))
  let events =
    support.numbered([
      Said(User("task")),
      support.reply(["a"]),
      step,
      support.reply(["a"]),
      step,
      support.reply(["a"]),
      step,
      support.reply(["a"]),
      step,
    ])
  let assert Ok(Summarize(..)) =
    handler.handle(
      support.holding(events),
      Command(..command, limits: Limits(3000, 1000, 0, 3000, None)),
    )
  Nil
}

/// The reasoning goes back to the model, so it takes room in the request:
/// `,"reasoning_content":""` is 23 bytes, and two quotes take two more.
pub fn the_estimate_grows_with_the_reasoning_test() -> Nil {
  let tokens = fn(reasoning) {
    let step = [
      Said(ModelReply("", reasoning, [ToolCall("a", "atlas.read", "{}")])),
      Said(ToolResult("a", "A", None)),
    ]
    let events = support.holding(support.numbered([Said(User("task")), ..step]))
    let assert Ok(Fits(tokens:, ..)) = handler.handle(events, command)
    tokens
  }
  assert tokens("say \"yes\"") - tokens("") == 23 + 9 + 2
}

pub fn a_reply_without_its_results_is_not_sent_test() -> Nil {
  let events = support.numbered([Said(User("task")), support.reply(["a"])])
  assert handler.handle(support.holding(events), command)
    == Error(handler.CallsOpen)
}

pub fn refusals_are_typed_test() -> Nil {
  let handle = fn(error) { handler.handle(support.failing(error), command) }
  assert handle(ports.StoreUnavailable) == Error(handler.TryAgain)
  assert handle(ports.StoreDefect("x")) == Error(handler.Failed("x"))
  assert handler.handle(support.holding([]), Command(..command, turn_id: ""))
    == Error(handler.Rejected(domain.InvalidTurnId))
  assert handler.handle(
      support.holding([]),
      Command(..command, limits: Limits(0, 1, 0, 0, None)),
    )
    == Error(handler.Rejected(domain.InvalidNumber))
}
