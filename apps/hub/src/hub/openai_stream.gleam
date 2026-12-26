//// The answer to a taken message as a stream of chunks (ADR-0117). Mist
//// writes them as they are, so that a comment can keep a quiet stream open.

import gleam/erlang/process.{type Subject}
import gleam/http/request.{type Request}
import gleam/http/response.{type Response}
import gleam/list
import gleam/option.{None, Some}
import hub/context.{type Context}
import hub/openai_taken.{type Taken}
import hub/openai_watch as watch
import hub/openai_wire as wire
import mist

/// A stream with nothing to say writes this often, so that nobody on the way
/// takes it for dead and a client that left is noticed.
const quiet_looks = 20

type Stream {
  Stream(
    subject: Subject(Look),
    progress: watch.Progress,
    /// Whether the opening chunk has gone out.
    opened: Bool,
    /// Looks since something was written.
    quiet: Int,
  )
}

type Look {
  Look
}

pub fn open(
  request: Request(mist.Connection),
  context: Context,
  taken: Taken,
) -> Response(mist.ResponseData) {
  let head =
    response.new(200)
    |> response.set_header("content-type", "text/event-stream")
    |> response.set_header("cache-control", "no-store")
    |> response.set_header("x-accel-buffering", "no")
    |> response.set_header(openai_taken.conversation_header, taken.conversation)
  mist.chunked(
    request,
    head,
    fn(subject) {
      process.send(subject, Look)
      Stream(subject:, progress: watch.start, opened: False, quiet: 0)
    },
    fn(state, _, connection) { look(context, taken, state, connection) },
  )
}

fn look(
  context: Context,
  taken: Taken,
  state: Stream,
  connection: mist.Connection,
) -> mist.ChunkNext(Stream) {
  let #(progress, texts, end) = watch.step(context, taken.asked, state.progress)
  let completion = openai_taken.named(taken.completion, progress)
  // The id of the completion is the turn, so the opening waits for it.
  let opening = case state.opened, progress.turn, end {
    False, Some(_), _ | False, None, Some(_) -> [wire.opening(completion)]
    _, _, _ -> []
  }
  let said = progress.said
  let ending = case end {
    None -> []
    Some(watch.Answered) -> [wire.closing(completion), "[DONE]"]
    Some(watch.Waits) -> [
      wire.delta(
        completion,
        openai_taken.note_after(said, wire.waits(taken.conversation)),
      ),
      wire.closing(completion),
      "[DONE]",
    ]
    Some(watch.Stopped) -> [
      wire.delta(completion, openai_taken.note_after(said, wire.stopped)),
      wire.closing(completion),
      "[DONE]",
    ]
    Some(watch.Failed(code)) -> [
      wire.error(500, code, openai_taken.failure(taken, code)),
    ]
    Some(watch.Lost) -> [
      wire.error(
        500,
        "conversation_lost",
        openai_taken.failure(taken, "conversation_lost"),
      ),
    ]
  }
  let events =
    list.flatten([
      opening,
      list.map(texts, wire.delta(completion, _)),
      ending,
    ])
  let frames = case events {
    [] if state.quiet >= quiet_looks -> [": keep-alive\n\n"]
    events -> list.map(events, fn(data) { "data: " <> data <> "\n\n" })
  }
  let sent =
    list.try_each(frames, fn(frame) {
      mist.send_chunk(connection, <<frame:utf8>>)
    })
  case sent, end {
    Error(Nil), _ -> mist.chunk_stop()
    Ok(Nil), Some(_) -> mist.chunk_stop()
    Ok(Nil), None -> {
      process.send_after(state.subject, openai_taken.look_every_ms, Look)
      let quiet = case frames {
        [] -> state.quiet + 1
        _ -> 0
      }
      mist.chunk_continue(
        Stream(
          ..state,
          progress:,
          opened: state.opened || opening != [],
          quiet:,
        ),
      )
    }
  }
}
