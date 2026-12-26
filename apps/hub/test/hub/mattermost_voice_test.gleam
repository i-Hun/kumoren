//// A voice message of a chat: it becomes a message, and its answer comes back
//// as sound too. No sandbox is needed, and both are counted.

import gleam/bit_array
import gleam/erlang/process.{type Subject}
import gleam/list
import gleam/option.{Some}
import gleam/string
import hub/context.{type Context, Context, Mattermost}
import hub/dictation_support
import hub/mattermost/poller
import hub/mattermost_support.{type Hub, type Person, Hub}
import hub/speech_support
import hub/spending
import hub/support
import mattermost
import models
import sessions

/// A tenth of a second of silence, made by ffmpeg with libopus.
const silence =
  "T2dnUwACAAAAAAAAAAB9Hnw5AAAAAEtBqVkBE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAAAAAAAAAAAH0efDkBAAAAgvHBmQE+T3B1c1RhZ3MNAAAATGF2ZjYwLjE2LjEwMQEAAAAdAAAAZW5jb2Rlcj1MYXZjNjAuMzEuMTAyIGxpYm9wdXNPZ2dTAAT4EwAAAAAAAH0efDkCAAAAgOzBaAYHBgYGBgYIC+S5oLyECAfGsw7GCAfGsw7GCAfGsw7GCAfGsw7GCAfGsw7G"

fn voice_file() -> BitArray {
  let assert Ok(file) = bit_array.base64_decode(silence)
  file
}

/// What the bot did, in its order.
type Seen {
  Said(text: String, files: Int)
  Uploaded(name: String, content: BitArray)
}

fn voice_post(person: Person, file_name: String) -> mattermost.Post {
  mattermost.Post(..mattermost_support.post(person, ""), files: [
    mattermost.File(id: "f1", name: file_name, bytes: 207),
  ])
}

/// One pass, and what the bot did in the channel of this person.
fn pass(
  hub: Hub,
  person: Person,
  posts: List(mattermost.Post),
  file: BitArray,
) -> List(Seen) {
  let seen: Subject(Seen) = process.new_subject()
  let own = person.channel.id
  let api =
    mattermost.Api(
      surface: mattermost.on_mattermost,
      me: fn() { Ok(mattermost_support.bot) },
      channels: fn() { Ok([mattermost_support.newer(person.channel)]) },
      posts: fn(_, _) { Ok(posts) },
      send: fn(channel, text, files) {
        case channel == own {
          True -> process.send(seen, Said(text, list.length(files)))
          False -> Nil
        }
        Ok(Nil)
      },
      file: fn(_) { Ok(Some(file)) },
      upload: fn(channel, name, content) {
        case channel == own {
          True -> process.send(seen, Uploaded(name, content))
          False -> Nil
        }
        Ok(mattermost.Stored(name))
      },
    )
  let bot = Mattermost(store: hub.store, api:)
  poller.pass(Context(..hub.context, mattermost: Some(bot)))
  mattermost_support.drain(seen)
}

/// A hub that writes down every recording as `words` and reads answers aloud.
fn with_hub(
  words: Result(String, models.Interrupted),
  run: fn(Hub, Subject(BitArray)) -> Nil,
) -> Nil {
  use hub <- mattermost_support.hub
  let heard = process.new_subject()
  let context: Context =
    dictation_support.dictating(hub.context, words, heard)
    |> speech_support.speaking(Ok(<<"sound":utf8>>))
  run(Hub(..hub, context:), heard)
}

/// How many recordings went to the server since the last look.
fn recordings(heard: Subject(BitArray)) -> Int {
  list.length(mattermost_support.drain(heard))
}

fn texts(hub: Hub, person: Person) -> List(String) {
  list.map(mattermost_support.entries(hub, person), fn(entry) {
    let sessions.Entry(text:, ..) = entry
    text
  })
}

pub fn a_voice_message_becomes_a_turn_and_is_answered_aloud_test() -> Nil {
  let spoken = support.fresh("what is the time")
  use hub, heard <- with_hub(Ok(spoken))
  let person = mattermost_support.linked(hub)
  let post = voice_post(person, "voice.ogg")
  assert pass(hub, person, [post], voice_file()) == []
  let text = spoken <> "\n\n[voice message, written down by the server]"
  assert texts(hub, person) == [text]
  assert recordings(heard) == 1
  mattermost_support.finish(hub, mattermost_support.claim(hub, text))
  let assert [Said(answered, 0), Uploaded("answer.mp3", <<"sound":utf8>>), last] =
    pass(hub, person, [post], voice_file())
  assert string.contains(answered, "the answer")
  assert last == Said("", 1)
  // Neither is paid again at a later pass.
  assert pass(hub, person, [post], voice_file()) == []
  assert recordings(heard) == 0
  let assert Ok(report) = spending.report(hub.db)
  let assert [line] =
    string.split(report, "\n")
    |> list.filter(string.starts_with(_, person.id <> "  "))
  // Two requests: the recording and the answer read aloud.
  assert string.contains(line, "  2  ")
}

pub fn a_typed_message_is_not_answered_aloud_test() -> Nil {
  use hub, heard <- with_hub(Ok("unused"))
  let person = mattermost_support.linked(hub)
  let text = support.fresh("typed")
  let post = mattermost_support.post(person, text)
  assert pass(hub, person, [post], voice_file()) == []
  mattermost_support.finish(hub, mattermost_support.claim(hub, text))
  let assert [Said(..)] = pass(hub, person, [post], voice_file())
  assert recordings(heard) == 0
}

pub fn what_is_no_voice_message_stays_a_file_test() -> Nil {
  use hub, heard <- with_hub(Ok("unused"))
  let person = mattermost_support.linked(hub)
  // Without a sandbox a file is refused, as before.
  let assert [Said(refusal, _)] =
    pass(hub, person, [voice_post(person, "notes.ogg")], <<"OggS":utf8>>)
  assert string.contains(refusal, "no sandbox")
  let other = mattermost_support.linked(hub)
  let assert [Said(refusal, _)] =
    pass(hub, other, [voice_post(other, "report.csv")], voice_file())
  assert string.contains(refusal, "no sandbox")
  assert recordings(heard) == 0
}

pub fn a_recording_that_is_not_written_down_is_said_so_test() -> Nil {
  let lost = Error(models.Interrupted(models.Lost("timeout")))
  use hub, _heard <- with_hub(lost)
  let person = mattermost_support.linked(hub)
  let assert [Said(refusal, _)] =
    pass(hub, person, [voice_post(person, "voice.ogg")], voice_file())
  assert string.contains(refusal, "was not written down")
  assert texts(hub, person) == []
}
