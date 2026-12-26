import gleam/option.{None, Some}
import gleam/string
import history/domain.{
  Compacted, ModelReply, ResultRetold, Said, Summarized, ToolResult, User,
}
import history/planner.{Fits, Limits}
import history/size
import history/support
import history/working_copy

const density = Some(size.Density(1000, 5000))

const limits = Limits(4000, 2000, 0, 4000, density)

pub fn a_turn_summary_is_new_until_the_next_reply_test() -> Nil {
  let task = User("task")
  let reply = ModelReply("continue", "", [])
  let summary = User(working_copy.summary_prefix <> "done")
  let events =
    support.numbered([
      Said(task),
      Said(ModelReply("earlier", "", [])),
      Said(reply),
      Compacted(Summarized(2, "done")),
    ])
  let assert Fits([_, _, _], tokens) = planner.plan(events, limits)
  let opening = size.weigh(size.estimate(task), density)
  assert tokens == opening + size.estimate(summary) + size.estimate(reply)

  let next = ModelReply("answer", "", [])
  let assert Fits(tokens: sent, ..) =
    planner.plan(support.add(events, Said(next)), limits)
  assert sent
    == opening
    + size.weigh(size.estimate(summary), density)
    + size.weigh(size.estimate(reply), density)
    + size.estimate(next)
}

pub fn the_newest_exchange_is_unmeasured_even_after_reordering_test() -> Nil {
  let task = User("task")
  let events = support.numbered([Said(task)])
  let answer = string.repeat("x", 1000)
  let exchanges = [#(7, ["first"], "short"), #(2, ["next"], answer)]
  let assert Fits(tokens:, ..) =
    planner.plan_session(events, limits, None, [], exchanges)
  assert tokens
    == size.weigh(size.estimate(User("first")), density)
    + size.weigh(size.estimate(ModelReply("short", "", [])), density)
    + size.estimate(User("next"))
    + size.estimate(ModelReply(answer, "", []))
    + size.estimate(task)
}

pub fn a_session_summary_has_no_record_of_being_sent_test() -> Nil {
  let task = User("task")
  let reply = ModelReply("continue", "", [])
  let events = support.numbered([Said(task), Said(reply)])
  let assert Fits(tokens:, ..) =
    planner.plan_session(events, limits, Some("done"), [], [])
  assert tokens
    == size.estimate(User(working_copy.summary_prefix <> "done"))
    + size.weigh(size.estimate(task), density)
    + size.estimate(reply)
}

pub fn a_retold_result_is_new_until_the_next_reply_test() -> Nil {
  let reply = ModelReply("continue", "", [])
  let events =
    support.numbered([
      Said(User("task")),
      support.reply(["a"]),
      Said(ToolResult("a", string.repeat("x", 1000), None)),
      Said(reply),
      Compacted(ResultRetold(3, "short version")),
    ])
  let assert Fits([task, call, result, _], tokens) =
    planner.plan(events, limits)
  let opening =
    size.weigh(size.estimate(task), density)
    + size.weigh(size.estimate(call), density)
  assert tokens == opening + size.estimate(result) + size.estimate(reply)

  let next = ModelReply("answer", "", [])
  let assert Fits(tokens: sent, ..) =
    planner.plan(support.add(events, Said(next)), limits)
  assert sent
    == opening
    + size.weigh(size.estimate(result), density)
    + size.weigh(size.estimate(reply), density)
    + size.estimate(next)
}
