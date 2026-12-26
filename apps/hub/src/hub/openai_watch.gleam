//// What one look at a conversation gives to a program that waits for the answer
//// to its message: the new parts of the reply, and whether it has ended. The
//// parts come from the journal, under the same checks as the event stream.

import audit
import gleam/dict
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import hub/api_caller.{type Caller}
import hub/context.{type Context}
import hub/mcp_endpoint/transcript
import hub/openai_wire as wire
import hub/reply
import hub/reply_text
import hub/turn_events/frame
import hub/turn_events/stream
import sessions

/// The message of the program that is being answered.
pub type Asked {
  Asked(caller: Caller, session_id: String, sequence: Int)
}

pub type Progress {
  Progress(
    turn: Option(String),
    /// The number of the last event of the turn that was read.
    after: Int,
    /// The model request of the last part, and the parts of it so far.
    request: Option(String),
    shown: String,
    /// Whether any text was given.
    said: Bool,
  )
}

pub const start = Progress(None, 0, None, "", False)

pub type End {
  Answered
  /// It waits for an approval or an answer, which a program cannot give.
  Waits
  Stopped
  Failed(code: String)
  /// The conversation is gone, or the program may not read it any more.
  Lost
}

/// The texts to pass on, and `Some` once nothing more will come.
pub fn step(
  context: Context,
  asked: Asked,
  progress: Progress,
) -> #(Progress, List(String), Option(End)) {
  case sessions.read_session(context.turns, session_id: asked.session_id) {
    Error(refusal) ->
      case reply.refuse(refusal).status {
        503 -> #(progress, [], None)
        _ -> #(progress, [], Some(Lost))
      }
    Ok(entries) ->
      case answering(entries, asked.sequence) {
        None -> #(progress, [], None)
        Some(turn) -> look(context, asked, of(progress, turn.turn_id), turn)
      }
  }
}

/// The turn that answers the message. A message to a running turn is a
/// correction of it, or waits for a turn of its own.
fn answering(
  entries: List(sessions.Entry),
  sequence: Int,
) -> Option(sessions.Turn) {
  let #(earlier, rest) =
    list.split_while(entries, fn(entry) { entry.sequence != sequence })
  let latest =
    list.fold(earlier, None, fn(found, entry) { option.or(entry.turn, found) })
  case rest {
    [sessions.Entry(turn: Some(turn), ..), ..] -> Some(turn)
    [sessions.Entry(correction: Some(sessions.Read), ..), ..] -> latest
    [sessions.Entry(correction: Some(sessions.Unread), ..), ..] ->
      option.then(latest, running)
    [sessions.Entry(correction: None, ..), ..] | [] -> None
  }
}

fn running(turn: sessions.Turn) -> Option(sessions.Turn) {
  case turn.state {
    sessions.Running | sessions.Waiting -> Some(turn)
    sessions.Stopping
    | sessions.Stopped
    | sessions.Done(..)
    | sessions.Failed(_) -> None
  }
}

fn of(progress: Progress, turn_id: String) -> Progress {
  case progress.turn == Some(turn_id) {
    True -> progress
    False -> Progress(..start, turn: Some(turn_id), said: progress.said)
  }
}

fn look(
  context: Context,
  asked: Asked,
  progress: Progress,
  turn: sessions.Turn,
) -> #(Progress, List(String), Option(End)) {
  case parts(context, asked, progress, turn.turn_id) {
    NotToBeRead -> #(progress, [], Some(Lost))
    Read(progress, texts) ->
      case turn.state {
        sessions.Done(answer:, ..) -> {
          let #(progress, rest) = rest(progress, wire.readable(answer))
          #(progress, list.append(texts, rest), Some(Answered))
        }
        sessions.Failed(code:) -> #(progress, texts, Some(Failed(code)))
        sessions.Stopped -> #(progress, texts, Some(Stopped))
        sessions.Waiting ->
          case transcript.asks_a_person(context, turn.turn_id) {
            Ok(True) -> #(progress, texts, Some(Waits))
            Ok(False) | Error(_) -> #(progress, texts, None)
          }
        sessions.Running | sessions.Stopping -> #(progress, texts, None)
      }
  }
}

type Parts {
  Read(progress: Progress, texts: List(String))
  NotToBeRead
}

/// The parts of the reply that the journal has after the position.
fn parts(
  context: Context,
  asked: Asked,
  progress: Progress,
  turn_id: String,
) -> Parts {
  let next =
    stream.next(
      context,
      asked.caller,
      asked.session_id,
      turn_id,
      progress.after,
    )
  case next {
    stream.Stop -> NotToBeRead
    stream.Retry -> Read(progress, [])
    stream.Send(page:, texts:) -> {
      let #(progress, found) =
        list.fold(page.events, #(progress, []), fn(done, recorded) {
          part(done.0, done.1, recorded, texts)
        })
      Read(progress, list.reverse(found))
    }
  }
}

fn part(
  progress: Progress,
  found: List(String),
  recorded: audit.Recorded,
  texts: frame.Texts,
) -> #(Progress, List(String)) {
  let progress = Progress(..progress, after: recorded.sequence)
  let text = {
    use number <- option.then(frame.part_number(recorded))
    dict.get(texts, number) |> option.from_result
  }
  case recorded.event.kind == reply_text.kind, text {
    True, Some(text) -> {
      let request = request_of(recorded)
      // Another request of the model writes its own paragraph.
      let #(shown, before) = case progress.request == request {
        True -> #(progress.shown, "")
        False ->
          case progress.said {
            True -> #("", "\n\n")
            False -> #("", "")
          }
      }
      #(Progress(..progress, request:, shown: shown <> text, said: True), [
        before <> text,
        ..found
      ])
    }
    _, _ -> #(progress, found)
  }
}

fn request_of(recorded: audit.Recorded) -> Option(String) {
  case dict.get(recorded.event.facts, "request_id") {
    Ok(audit.Code(id)) -> Some(id)
    Ok(audit.Number(_)) | Error(Nil) -> None
  }
}

/// What of the finished answer was not passed on as parts.
fn rest(progress: Progress, answer: String) -> #(Progress, List(String)) {
  let more = case progress.shown {
    "" if progress.said -> "\n\n" <> answer
    "" -> answer
    shown -> {
      let tail = fn() { string.drop_start(answer, string.length(shown)) }
      case string.starts_with(answer, shown) {
        True -> tail()
        False -> "\n\n" <> answer
      }
    }
  }
  case more {
    "" -> #(progress, [])
    _ -> #(Progress(..progress, shown: answer, said: True), [more])
  }
}
