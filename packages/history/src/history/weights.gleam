//// What the last measured request tells us about the next working copy.

import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/set.{type Set}
import history/domain.{
  type Recorded, CallHeld, CallStarted, Compacted, ModelReply, ResultRemoved,
  ResultRetold, ResultShortened, Said, Summarized, System, ToolResult, User,
}
import history/size
import history/working_copy.{type Line, Line}

/// Room for the user message around an image: its role and its label.
const image_room = 96

/// The session summary has no event telling us when it was written. Keep it
/// distinct from the person's retained words at 0 and the exchanges above 0.
const summary_position = -1

pub fn session_summary(text: String) -> Line {
  Line(summary_position, User(working_copy.summary_prefix <> text))
}

pub type Weights {
  Weights(past: fn(Line) -> Int, turn: fn(Line) -> Int)
}

fn estimate(line: Line) -> Int {
  size.estimate(line.message)
}

pub fn for_request(
  events: List(Recorded),
  exchanges: List(#(Int, List(String), String)),
  density: Option(size.Density),
) -> Weights {
  case density {
    None -> Weights(estimate, estimate)
    Some(size.Density(..)) -> {
      let #(reply, changed) = last_request(events)
      // Before the first reply of a turn the newest exchange still contains
      // the previous turn's answer, which that request did not see.
      let newest = case reply {
        0 -> list.fold(exchanges, 0, fn(n, exchange) { int.max(n, exchange.0) })
        _ -> 0
      }
      let past = fn(line: Line) {
        case
          line.sequence != summary_position
          && { reply > 0 || line.sequence < newest }
        {
          True -> size.weigh(estimate(line), density)
          False -> estimate(line)
        }
      }
      let turn = fn(line: Line) {
        case line.sequence < reply && !set.contains(changed, line.sequence) {
          True -> size.weigh(estimate(line), density)
          False -> estimate(line)
        }
      }
      Weights(past, turn)
    }
  }
}

/// A checkpoint changes the text at an older position without moving it.
/// Only a later reply shows that the new text has been sent.
fn last_request(events: List(Recorded)) -> #(Int, Set(Int)) {
  list.fold(events, #(0, set.new()), fn(state, recorded) {
    case recorded.event {
      Said(ModelReply(..)) -> #(recorded.sequence, set.new())
      Compacted(Summarized(position, _))
      | Compacted(ResultRetold(position, _))
      | Compacted(ResultShortened(position, _))
      | Compacted(ResultRemoved(position)) -> #(
        state.0,
        set.insert(state.1, position),
      )
      Said(System(_))
      | Said(User(_))
      | Said(ToolResult(..))
      | CallStarted(_)
      | CallHeld(_) -> state
    }
  })
}

pub fn tokens(
  lines: List(Line),
  image_tokens: Int,
  weight: fn(Line) -> Int,
) -> Int {
  list.fold(lines, 0, fn(total, line) {
    let image = case line.message {
      ToolResult(image: Some(_), ..) -> image_tokens + image_room
      ToolResult(image: None, ..) | System(_) | User(_) | ModelReply(..) -> 0
    }
    total + weight(line) + image
  })
}
