//// Which messages of the person stay word for word when the work around them
//// is summarised. Pure.

import gleam/int
import gleam/list
import history/authorship
import history/domain.{ModelReply, System, ToolResult, User}
import history/size
import history/working_copy.{type Line, Line}

/// The part of the room after the opening that such messages may take.
const share = 4

pub fn budget(limit: Int, opening: Int) -> Int {
  int.max(0, limit - opening) / share
}

/// The lines that a summary through `cut` covers.
pub fn through(lines: List(Line), cut: Int) -> List(Line) {
  list.take_while(lines, fn(line) { line.sequence <= cut })
}

/// Leaves out what the engine wrote as a message of the user, and what another
/// program sent in one. A summary still retells that.
pub fn by_person(lines: List(Line)) -> List(Line) {
  list.filter_map(lines, fn(line) {
    case line.message {
      User(text) ->
        case authorship.engine_wrote(text) {
          True -> Error(Nil)
          False -> Ok(Line(line.sequence, User(authorship.own_words(text))))
        }
      System(_) | ModelReply(..) | ToolResult(..) -> Error(Nil)
    }
  })
}

/// The newest lines that take at most `budget` tokens together, in their
/// order. The oldest give way first; a line that alone is over what is left
/// does not take the older ones with it.
pub fn newest(lines: List(Line), budget: Int) -> List(Line) {
  let #(kept, _) =
    list.fold_right(lines, #([], budget), fn(state, line) {
      let #(kept, left) = state
      let rest = left - size.estimate(line.message)
      case rest >= 0 {
        True -> #([line, ..kept], rest)
        False -> state
      }
    })
  kept
}

/// One budget for two runs of lines, `older` before `newer`. The lines of
/// `older` are at sequence 0, those of `newer` above it.
pub fn split(
  older: List(Line),
  newer: List(Line),
  budget: Int,
) -> #(List(Line), List(Line)) {
  newest(list.append(older, newer), budget)
  |> list.partition(fn(line) { line.sequence == 0 })
}
