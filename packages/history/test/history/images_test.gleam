//// The image of a tool result in the working copy: when it stays, when it goes
//// and what it costs.

import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import history/codec
import history/domain.{
  type Event, type Message, Compacted, ModelReply, ResultRemoved, ResultRetold,
  ResultShortened, Said, Summarized, System, ToolResult, User,
}
import history/planner.{Fits, Limits, Summarize}
import history/support

fn shown(id: String, image: String) -> List(Event) {
  [support.reply([id]), Said(ToolResult(id, "a.png", Some(image)))]
}

fn limits(image_tokens: Int) -> planner.Limits {
  Limits(10_000, 1000, image_tokens, 10_000, None)
}

fn plan(events: List(Event)) -> #(List(Message), Int) {
  let assert Fits(messages:, tokens:) =
    planner.plan(support.numbered([Said(User("task")), ..events]), limits(1500))
  #(messages, tokens)
}

fn images(messages: List(Message)) -> List(Option(String)) {
  list.filter_map(messages, fn(message) {
    case message {
      ToolResult(image:, ..) -> Ok(image)
      System(_) | User(_) | ModelReply(..) -> Error(Nil)
    }
  })
}

pub fn an_image_counts_its_tokens_test() -> Nil {
  let #(messages, with_image) = plan(shown("a", "x"))
  assert images(messages) == [Some("x")]
  let #(_, without) =
    plan([support.reply(["a"]), Said(ToolResult("a", "a.png", None))])
  assert with_image == without + 1500 + 96
}

/// The result is shorter than the notice about its removal, and the image goes
/// all the same.
pub fn an_image_goes_with_a_removed_or_retold_result_test() -> Nil {
  use edit <- list.each([
    ResultRemoved(3),
    ResultRetold(3, "a chart with three bars, the last one is the highest"),
  ])
  let #(messages, tokens) =
    plan(list.append(shown("a", "x"), [Compacted(edit)]))
  assert images(messages) == [None]
  let assert Ok(ToolResult(content:, ..)) = list.last(messages)
  assert string.starts_with(content, "[tool result 3: re")
  assert tokens < 1500
}

pub fn a_shortened_result_keeps_its_image_test() -> Nil {
  let long = Said(ToolResult("a", string.repeat("p", 900), Some("x")))
  let #(messages, _) =
    plan([support.reply(["a"]), long, Compacted(ResultShortened(3, 300))])
  assert images(messages) == [Some("x")]
}

pub fn an_image_shown_twice_is_sent_once_with_the_last_result_test() -> Nil {
  let twice = list.append(shown("a", "x"), shown("b", "x"))
  let #(messages, tokens) = plan(list.append(twice, shown("c", "y")))
  assert images(messages) == [None, Some("x"), Some("y")]
  assert tokens < 3 * 1500
  // Without the last result the earlier one shows it again.
  let #(messages, _) = plan(list.append(twice, [Compacted(ResultRemoved(5))]))
  assert images(messages) == [Some("x"), None]
}

pub fn a_model_without_images_gets_no_name_of_one_test() -> Nil {
  let events = support.numbered([Said(User("task")), ..shown("a", "x")])
  let assert Fits(messages:, tokens:) = planner.plan(events, limits(0))
  assert images(messages) == [None]
  assert tokens < 1500
}

/// The images are what makes the copy too long. The request for the summary
/// has none, so it fits although the images alone do not.
pub fn a_summary_takes_the_images_with_it_test() -> Nil {
  let names = ["1", "2", "3", "4", "5", "6", "7", "8"]
  let steps = list.flat_map(names, fn(name) { shown(name, name) })
  let events = [Said(User("task")), ..steps]
  let assert Summarize(through:, source:, ..) =
    planner.plan(support.numbered(events), limits(1500))
  assert list.filter(images(source), fn(image) { image != None }) == []
  // Counted with their images, seven results would not fit into the request.
  assert list.length(images(source)) == 7
  let summarized = Compacted(Summarized(through, "charts"))
  let assert Fits(messages:, ..) =
    planner.plan(
      support.numbered(list.append(events, [summarized])),
      limits(1500),
    )
  let left = list.drop(names, list.length(images(source)))
  assert images(messages) == list.map(left, Some)
}

/// Rows from before images have no such field, and new ones without an image
/// look the same.
pub fn an_old_row_is_read_and_written_as_before_test() -> Nil {
  let event = Said(ToolResult("a", "text", None))
  let body = "{\"call_id\":\"a\",\"content\":\"text\"}"
  assert codec.decode("tool_result", body) == Ok(event)
  assert codec.encode(event, None) == #("tool_result", body)
}

/// A text that looks like the field is only a text.
pub fn a_text_cannot_name_an_image_test() -> Nil {
  let text = "\",\"image\":\"x\"}"
  let event = Said(ToolResult("a", text, None))
  let #(kind, body) = codec.encode(event, None)
  assert codec.decode(kind, body) == Ok(event)
}
