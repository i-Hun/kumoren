//// The messages that the model sees, computed from the history alone. Nothing
//// stores the copy, so nothing is lost with it. Pure.

import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import history/domain.{
  type Checkpoint, type Message, type Recorded, CallHeld, CallStarted, Compacted,
  ModelReply, ResultRemoved, ResultRetold, ResultShortened, Said, Summarized,
  System, ToolResult, User,
}
import history/excerpt

/// A message with the number of the event it comes from. A summary has the
/// number of the last event it covers.
pub type Line {
  Line(sequence: Int, message: Message)
}

/// What the model sees, before the limits of the model are known.
pub type WorkingCopy {
  WorkingCopy(
    /// The messages before the first reply: the task. They always stay as is.
    opening: List(Line),
    /// The summary, if any, and the messages after it.
    rest: List(Line),
  )
}

/// The message that carries a summary. The prefix tells the model what it is.
pub const summary_prefix = "Summary of the earlier work:\n"

/// A session cut covers the opening, every correction and the checked answer
/// of an exchange together. Queue order, not the receipt, gives its position.
pub fn exchanges(past: List(#(Int, List(String), String))) -> List(Line) {
  list.index_map(past, fn(exchange, index) {
    let #(_, asked, answer) = exchange
    let sequence = index + 1
    list.fold_right(
      asked,
      [Line(sequence, ModelReply(answer, "", []))],
      fn(lines, text) { [Line(sequence, User(text)), ..lines] },
    )
  })
  |> list.flatten
}

/// What the person wrote after the opening, in order.
pub fn said(events: List(Recorded)) -> List(Line) {
  list.drop_while(events, is_opening)
  |> list.filter_map(fn(recorded) {
    case recorded.event {
      Said(User(text)) -> Ok(Line(recorded.sequence, User(text)))
      Said(System(_))
      | Said(ModelReply(..))
      | Said(ToolResult(..))
      | Compacted(_)
      | CallStarted(_)
      | CallHeld(_) -> Error(Nil)
    }
  })
}

/// A tool result longer than `result_bytes` is shortened, edited or not. The
/// notice that says so and an edit add a few bytes of their own, and neither
/// makes a result longer than it was. An image goes with a result that is
/// removed or retold. One that several results show stays with the last of
/// them, so what a summary leaves behind never grows.
pub fn project(events: List(Recorded), result_bytes: Int) -> WorkingCopy {
  let edits = list.filter_map(events, edit)
  let #(opening, later) = list.split_while(events, is_opening)
  let #(covered, summary) =
    list.fold(events, #(0, []), fn(found, recorded) {
      case recorded.event {
        Compacted(Summarized(through:, summary:)) -> #(through, [
          Line(through, User(summary_prefix <> summary)),
        ])
        Compacted(ResultRemoved(..))
        | Compacted(ResultShortened(..))
        | Compacted(ResultRetold(..))
        | Said(_)
        | CallStarted(_)
        | CallHeld(_) -> found
      }
    })
  let kept =
    list.filter(later, fn(recorded) { recorded.sequence > covered })
    |> lines(edits, result_bytes)
    |> images_once
  WorkingCopy(
    opening: lines(opening, [], result_bytes),
    rest: list.append(summary, kept),
  )
}

fn images_once(lines: List(Line)) -> List(Line) {
  let #(lines, _) =
    list.fold_right(lines, #([], []), fn(state, line) {
      let #(lines, shown) = state
      case line.message {
        ToolResult(image: Some(name), ..) ->
          case list.contains(shown, name) {
            True -> #([without_image(line), ..lines], shown)
            False -> #([line, ..lines], [name, ..shown])
          }
        ToolResult(image: None, ..) | System(_) | User(_) | ModelReply(..) -> #(
          [line, ..lines],
          shown,
        )
      }
    })
  lines
}

/// Keeps the text of a result. Any other line stays as it is.
pub fn without_image(line: Line) -> Line {
  case line.message {
    ToolResult(call_id:, content:, ..) ->
      Line(line.sequence, ToolResult(call_id:, content:, image: None))
    System(_) | User(_) | ModelReply(..) -> line
  }
}

/// The copy in the order in which the model reads it.
pub fn messages(copy: WorkingCopy) -> List(Message) {
  list.append(copy.opening, copy.rest) |> list.map(fn(line) { line.message })
}

fn is_opening(recorded: Recorded) -> Bool {
  case recorded.event {
    Said(System(_)) | Said(User(_)) -> True
    Said(ModelReply(..))
    | Said(ToolResult(..))
    | Compacted(_)
    | CallStarted(_)
    | CallHeld(_) -> False
  }
}

/// The event changes no single result.
type NoEdit {
  NoEdit
}

fn edit(recorded: Recorded) -> Result(#(Int, Checkpoint), NoEdit) {
  case recorded.event {
    Compacted(ResultRemoved(result:) as edit)
    | Compacted(ResultShortened(result:, ..) as edit)
    | Compacted(ResultRetold(result:, ..) as edit) -> Ok(#(result, edit))
    Compacted(Summarized(..)) | Said(_) | CallStarted(_) | CallHeld(_) ->
      Error(NoEdit)
  }
}

fn lines(
  events: List(Recorded),
  edits: List(#(Int, Checkpoint)),
  result_bytes: Int,
) -> List(Line) {
  // The latest edit of a result wins.
  let edits = list.reverse(edits)
  list.filter_map(events, fn(recorded) {
    let sequence = recorded.sequence
    case recorded.event {
      Said(ToolResult(call_id:, content:, image:)) -> {
        let #(content, image) = case list.key_find(edits, sequence) {
          Error(Nil) -> #(shortened(sequence, content, result_bytes), image)
          Ok(edit) ->
            edited_result(sequence, content, image, edit, result_bytes)
        }
        Ok(Line(sequence, ToolResult(call_id:, content:, image:)))
      }
      Said(System(_) as message)
      | Said(User(_) as message)
      | Said(ModelReply(..) as message) -> Ok(Line(sequence, message))
      Compacted(_) | CallStarted(_) | CallHeld(_) -> Error(Nil)
    }
  })
}

/// Between a result and an edit of it, a summary must use the earlier text.
/// `extra` is the difference in request cost, without images.
type Revision {
  Revision(at: Int, before: Line, extra: Int)
}

pub opaque type SummaryEdits {
  SummaryEdits(initial: Dict(Int, Int), revisions: List(Revision))
}

pub fn no_edits() -> SummaryEdits {
  SummaryEdits(dict.new(), [])
}

/// Only needed when planning a turn summary. Keep the changes in journal
/// order so all candidate cuts can be priced in one pass.
pub fn summary_edits(
  events: List(Recorded),
  result_bytes: Int,
  estimate: fn(Message) -> Int,
) -> SummaryEdits {
  let covered = domain.summarized_through(events)
  let edits =
    list.filter_map(events, fn(row) {
      case edit(row) {
        Ok(#(result, change)) if result > covered ->
          Ok(#(row.sequence, result, change))
        Ok(_) | Error(NoEdit) -> Error(NoEdit)
      }
    })
  case edits {
    [] -> no_edits()
    _ -> {
      let results =
        list.fold(events, dict.new(), fn(results, row) {
          case row.event {
            Said(ToolResult(id, text, image)) if row.sequence > covered ->
              dict.insert(results, row.sequence, #(id, text, image, None))
            Said(System(_))
            | Said(User(_))
            | Said(ModelReply(..))
            | Said(ToolResult(..))
            | Compacted(_)
            | CallStarted(_)
            | CallHeld(_) -> results
          }
        })
      let #(_, initial, revisions) =
        list.fold(edits, #(results, dict.new(), []), fn(state, edit) {
          let #(at, sequence, change) = edit
          let #(results, initial, revisions) = state
          case dict.get(results, sequence) {
            Error(Nil) -> state
            Ok(#(id, text, image, prior)) -> {
              let before = case prior {
                None ->
                  ToolResult(id, shortened(sequence, text, result_bytes), None)
                Some(message) -> message
              }
              let #(content, _) =
                edited_result(sequence, text, image, change, result_bytes)
              let after = ToolResult(id, content, None)
              let extra = estimate(before) - estimate(after)
              let total = case dict.get(initial, sequence) {
                Ok(previous) -> previous + extra
                Error(Nil) -> extra
              }
              #(
                dict.insert(results, sequence, #(id, text, image, Some(after))),
                dict.insert(initial, sequence, total),
                [Revision(at, Line(sequence, before), extra), ..revisions],
              )
            }
          }
        })
      SummaryEdits(initial, list.reverse(revisions))
    }
  }
}

/// Start with the difference between the original and the current result.
/// Each edit ends its own contribution when the cut reaches that edit.
pub fn advance(
  edits: SummaryEdits,
  batch: List(Line),
  cut: Int,
) -> #(Int, SummaryEdits) {
  case edits.revisions {
    [] -> #(0, edits)
    revisions -> {
      let added =
        list.fold(batch, 0, fn(tokens, line) {
          case dict.get(edits.initial, line.sequence) {
            Ok(extra) -> tokens + extra
            Error(Nil) -> tokens
          }
        })
      let #(reached, pending) =
        list.split_while(revisions, fn(revision) { revision.at <= cut })
      let extra =
        list.fold(reached, added, fn(cost, revision) { cost - revision.extra })
      #(extra, SummaryEdits(edits.initial, pending))
    }
  }
}

/// Undo only edits after the chosen cut, newest first. Previously stored
/// summaries keep their place at the last event they cover.
pub fn summary_source(
  lines: List(Line),
  edits: SummaryEdits,
  cut: Int,
) -> List(Message) {
  let earlier =
    list.fold_right(edits.revisions, dict.new(), fn(earlier, revision) {
      case revision.at > cut && revision.before.sequence <= cut {
        True -> dict.insert(earlier, revision.before.sequence, revision.before)
        False -> earlier
      }
    })
  list.take_while(lines, fn(line) { line.sequence <= cut })
  |> list.map(fn(line) {
    case dict.get(earlier, line.sequence) {
      Ok(before) -> before.message
      Error(Nil) -> without_image(line).message
    }
  })
}

/// The text and the image that an edit leaves of a result.
fn edited_result(
  sequence: Int,
  content: String,
  image: Option(String),
  edit: Checkpoint,
  result_bytes: Int,
) -> #(String, Option(String)) {
  case edit, image {
    ResultShortened(..), _
    | ResultRemoved(..), None
    | ResultRetold(..), None
    | Summarized(..), None
    -> #(edited(sequence, content, edit, result_bytes), image)
    // The image is what takes the room: a longer text is fine.
    ResultRemoved(..), Some(_)
    | ResultRetold(..), Some(_)
    | Summarized(..), Some(_)
    -> #(replaced(sequence, content, edit, result_bytes), None)
  }
}

fn edited(
  sequence: Int,
  content: String,
  edit: Checkpoint,
  result_bytes: Int,
) -> String {
  case edit {
    ResultShortened(bytes:, ..) ->
      shortened(sequence, content, int.min(bytes, result_bytes))
    ResultRemoved(..) | ResultRetold(..) | Summarized(..) ->
      smaller(replaced(sequence, content, edit, result_bytes), content)
  }
}

/// What stands in the place of a result that is removed or retold.
fn replaced(
  sequence: Int,
  content: String,
  edit: Checkpoint,
  result_bytes: Int,
) -> String {
  case edit {
    ResultRemoved(..) -> notice(sequence, "removed")
    ResultRetold(text:, ..) ->
      notice(sequence, "retold")
      <> "\n"
      <> shortened(sequence, text, result_bytes)
    // These replace no single result.
    ResultShortened(..) | Summarized(..) ->
      shortened(sequence, content, result_bytes)
  }
}

fn shortened(sequence: Int, content: String, bytes: Int) -> String {
  let size = excerpt.size(content)
  case size <= bytes {
    True -> content
    False -> {
      let head = excerpt.head(content, bytes - bytes / 3)
      let tail = excerpt.tail(content, bytes / 3)
      let left_out = size - excerpt.size(head) - excerpt.size(tail)
      let mark =
        notice(sequence, int.to_string(left_out) <> " bytes left out here")
      smaller(head <> "\n" <> mark <> "\n" <> tail, content)
    }
  }
}

/// A notice must not make a short result longer.
fn smaller(replacement: String, content: String) -> String {
  case excerpt.size(replacement) < excerpt.size(content) {
    True -> replacement
    False -> content
  }
}

fn notice(sequence: Int, what: String) -> String {
  "[tool result "
  <> int.to_string(sequence)
  <> ": "
  <> what
  <> "; the hub keeps the full text]"
}
