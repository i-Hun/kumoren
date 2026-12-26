//// When the agent has to ask before it remembers: something from outside has
//// reached the conversation.

import gleam/list
import gleam/option.{None}
import history.{type Event, ModelReply, Said, ToolCall, ToolResult}
import hub/memory_consent

fn called(calls: List(#(String, String))) -> Event {
  let calls =
    calls
    |> list.map(fn(call) { ToolCall(id: call.0, name: call.1, arguments: "{}") })
  Said(ModelReply(text: "", reasoning: "", tool_calls: calls))
}

fn result(call_id: String, content: String) -> Event {
  Said(ToolResult(call_id:, content:, image: None))
}

fn after(tool: String, content: String) -> Bool {
  memory_consent.outside([called([#("c", tool)]), result("c", content)])
}

const own =
  "{\"id\":\"m-1\",\"from\":\"you\",\"date\":\"2026-12-24\",\"text\":\"a\"}"

const of_team =
  "{\"id\":\"m-2\",\"from\":\"team/web\",\"date\":\"2026-12-24\",\"text\":\"b\"}"

pub fn words_of_the_person_and_of_the_model_are_not_from_outside_test() -> Nil {
  assert !memory_consent.outside([])
  assert !memory_consent.outside([
    Said(history.System("rules")),
    Said(history.User("hello")),
    Said(ModelReply(text: "hi", reasoning: "", tool_calls: [])),
    called([#("c", "send")]),
    history.CallStarted("c"),
  ])
}

pub fn the_result_of_any_other_tool_is_from_outside_test() -> Nil {
  use tool <- list.each([
    "send", "call_tool", "find_tools", "bash", "read", "skills", "read_result",
    "session_search",
  ])
  assert after(tool, "text")
}

pub fn what_remember_answers_is_not_from_outside_test() -> Nil {
  assert !after("remember", "remembered, id: m-1")
}

pub fn what_schedule_answers_is_not_from_outside_test() -> Nil {
  assert !after("schedule", "scheduled, id: 1")
}

pub fn a_recall_of_own_records_alone_is_not_from_outside_test() -> Nil {
  assert !after("recall", "[" <> own <> "]")
  assert !after("recall", "[" <> own <> "," <> own <> "]")
  assert !after("recall", "nothing found")
}

/// The hub wrote these itself. Nothing but the exact words counts so.
pub fn the_own_answers_of_recall_are_not_from_outside_test() -> Nil {
  let answers = [memory_consent.unavailable, memory_consent.query_shape]
  use answer <- list.each(answers)
  assert !after("recall", answer)
  assert after("recall", answer <> " ")
  assert after("recall", "error: " <> answer)
  assert after("bash", answer)
}

/// A file that a person sent reaches the model through such a tool.
pub fn what_the_tools_of_files_give_is_from_outside_test() -> Nil {
  use tool <- list.each(["get_file", "send_file", "view_image", "call_tools"])
  assert after(tool, "the person can download a.txt, 1 bytes")
}

pub fn any_other_recall_is_from_outside_test() -> Nil {
  assert after("recall", "[" <> of_team <> "]")
  assert after("recall", "[" <> own <> "," <> of_team <> "]")
  // What does not parse counts.
  assert after("recall", "[{\"text\":\"a\"}]")
  assert after("recall", "error: tool_denied")
  assert after("recall", "[" <> own)
}

/// A model may give the same id to calls of different replies.
pub fn a_result_belongs_to_the_last_call_with_its_id_test() -> Nil {
  assert memory_consent.outside([
    called([#("c", "remember")]),
    result("c", "remembered"),
    called([#("c", "bash")]),
    result("c", "text"),
  ])
  assert !memory_consent.outside([
    called([#("c", "recall"), #("d", "remember")]),
    result("c", "nothing found"),
    result("d", "remembered"),
  ])
  assert memory_consent.outside([result("nobody", "text")])
}
