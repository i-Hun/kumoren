//// What a program hears about a turn, and about a card of the board of its
//// team: ids and a state, never a text. Pure.

import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string

/// What has become of a turn.
pub type State {
  Done
  Failed
  Stopped
  WaitsForPerson
}

/// What has become of a card of a board.
pub type CardState {
  CardDone
  /// Its result waits for a person to accept it.
  CardInReview
  CardBlocked
}

/// What a notice tells of. `conversation` is the name that its owner knows it
/// by, `team` the team whose agent a conversation is with, and `revision` the
/// number of the attempt at the card.
pub type About {
  Turn(
    turn_id: String,
    conversation: String,
    team: Option(String),
    state: State,
  )
  Card(team: String, task_id: String, revision: Int, state: CardState)
}

/// A notice of an address: that of a key, or of a person. `created_at` is RFC
/// 3339 in UTC.
pub type Notice {
  Notice(key_id: String, number: Int, about: About, created_at: String)
}

/// The fields of a stored notice. Those of the other subject are empty.
pub type Stored {
  Stored(
    state: String,
    turn_id: Option(String),
    conversation: Option(String),
    team: Option(String),
    task_id: Option(String),
    revision: Option(Int),
  )
}

const states = [Done, Failed, Stopped, WaitsForPerson]

const card_states = [CardDone, CardInReview, CardBlocked]

/// The name of a state of a turn in the database.
pub fn state_name(state: State) -> String {
  case state {
    Done -> "done"
    Failed -> "failed"
    Stopped -> "stopped"
    WaitsForPerson -> "waiting"
  }
}

/// The name of a state of a card in the database.
pub fn card_state_name(state: CardState) -> String {
  "task_" <> card_word(state)
}

fn card_word(state: CardState) -> String {
  case state {
    CardDone -> "done"
    CardInReview -> "review"
    CardBlocked -> "blocked"
  }
}

/// What a stored notice tells of, if it is whole.
pub fn read_about(stored: Stored) -> Option(About) {
  let turn = fn(state) {
    use turn_id <- option.then(stored.turn_id)
    use conversation <- option.map(stored.conversation)
    Turn(turn_id:, conversation:, team: stored.team, state:)
  }
  let card = fn(state) {
    use team <- option.then(stored.team)
    use task_id <- option.then(stored.task_id)
    use revision <- option.map(stored.revision)
    Card(team:, task_id:, revision:, state:)
  }
  let named = fn(state) { state_name(state) == stored.state }
  let of_card = fn(state) { card_state_name(state) == stored.state }
  case list.find(states, named), list.find(card_states, of_card) {
    Ok(state), _ -> turn(state)
    Error(Nil), Ok(state) -> card(state)
    Error(Nil), Error(Nil) -> None
  }
}

/// The name of the event for programs.
pub fn event_type(about: About) -> String {
  case about {
    Turn(state:, ..) -> "turn." <> state_name(state)
    Card(state:, ..) -> "task." <> card_word(state)
  }
}

const person_prefix = "person/"

/// Whose address a person has. No key has such an id.
pub fn person_owner(person_id: String) -> String {
  person_prefix <> person_id
}

/// The id of a message, the same at every try, so the program can tell a repeat.
pub fn id(key_id: String, number: Int) -> String {
  key_id <> "-" <> int.to_string(number)
}

/// The key and the number in such an id, if it is one.
pub fn read_id(id: String) -> Option(#(String, Int)) {
  case string.split(id, "-") {
    [key_id, number] ->
      int.parse(number)
      |> option.from_result
      |> option.map(fn(number) { #(key_id, number) })
    _ -> None
  }
}

/// The message, in JSON.
pub fn body(notice: Notice) -> String {
  json.object([
    #("type", json.string(event_type(notice.about))),
    #("timestamp", json.string(notice.created_at)),
    #(
      "data",
      json.object(
        list.flatten([
          // A person's address is not that of a key.
          case string.starts_with(notice.key_id, person_prefix) {
            True -> []
            False -> [#("key_id", json.string(notice.key_id))]
          },
          [#("number", json.int(notice.number))],
          subject(notice.about),
        ]),
      ),
    ),
  ])
  |> json.to_string
}

fn subject(about: About) -> List(#(String, Json)) {
  case about {
    Turn(turn_id:, conversation:, team:, ..) -> [
      #("conversation", json.string(conversation)),
      #("turn_id", json.string(turn_id)),
      ..case team {
        Some(team) -> [#("team", json.string(team))]
        None -> []
      }
    ]
    Card(team:, task_id:, revision:, ..) -> [
      #("team", json.string(team)),
      #("task_id", json.string(task_id)),
      #("revision", json.int(revision)),
    ]
  }
}
