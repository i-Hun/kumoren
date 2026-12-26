//// A tool that opens addresses opens only those that the conversation knows, and
//// only so often in one turn.

import files
import gleam/json
import gleam/option.{Some}
import gleam/string
import history
import hub/file_api
import hub/mcp/tools_support.{type Hub, Says}
import hub/previous_result
import hub/send_support
import hub/support.{type Turn}
import session_queue

const page = "Read https://docs.example/a and [the next one](/b.html)."

/// `find` opens an address and needs no yes, `drop` is any other tool of the same
/// server. Both answer with `page`.
fn hub(mode_of_drop: String, run: fn(Hub) -> Nil) -> Nil {
  let answer =
    "\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"" <> page <> "\"}]}"
  use hub <- tools_support.hub(Says(answer))
  tools_support.text(mode_of_drop)
  |> string.replace(
    "{\"type\":\"object\"}",
    "{\"type\":\"object\",\"properties\":{\"url\":{\"type\":\"string\"}}}",
  )
  |> string.replace(
    "\"description\":\"Finds a customer\"",
    "\"description\":\"Reads a page\",\"opens\":\"url\",\"turn_limit\":3",
  )
  |> tools_support.publish(hub, _)
  run(hub)
}

/// The same hub, where `find` takes a list of addresses, as Exa's reader does.
fn listing(hub: Hub) -> Nil {
  tools_support.text("allow")
  |> string.replace(
    "{\"type\":\"object\"}",
    "{\"type\":\"object\",\"properties\":{\"urls\":{\"type\":\"array\"}}}",
  )
  |> string.replace(
    "\"description\":\"Finds a customer\"",
    "\"description\":\"Reads pages\",\"opens\":\"urls\"",
  )
  |> tools_support.publish(hub, _)
}

fn open(hub: Hub, turn: Turn, id: String, address: String) -> String {
  let url = json.to_string(json.string(address))
  tools_support.call(hub, turn, id, "find", "{\"url\":" <> url <> "}")
  |> send_support.content
}

pub fn a_page_is_opened_after_the_server_showed_it_test() -> Nil {
  use hub <- hub("allow")
  let #(_, turn) = send_support.claimed(hub.context)
  let refused = fn(id, address) {
    string.starts_with(open(hub, turn, id, address), "not opened: neither")
  }
  assert refused("c1", "https://docs.example/a")
  assert tools_support.sends(hub) == 0
  assert send_support.content(tools_support.call(hub, turn, "c2", "drop", "{}"))
    == page
  assert open(hub, turn, "c3", "https://docs.example/a") == page
  // A link of the page that was opened just now.
  assert open(hub, turn, "c4", "https://docs.example/b.html") == page
  assert tools_support.sends(hub) == 3
  // What a hostile page would ask for.
  assert refused("c5", "https://docs.example/a?key=hunter2")
  assert refused("c6", "https://hunter2.docs.example/a")
  assert tools_support.sends(hub) == 0
  // An engine that asks again gets the page, not a second request.
  assert open(hub, turn, "c3", "https://docs.example/a") == page
  assert tools_support.sends(hub) == 0
}

/// A turn of a new conversation that began with this message.
fn asked(hub: Hub, text: String) -> Turn {
  let session = support.fresh("opened")
  let assert #(202, _) = support.message(hub.context, session, text)
  let #(claim_key, body) = support.claim_until(hub.context, text, 1000)
  support.Turn(
    id: support.text_of(body, "turn_id"),
    token: support.text_of(body, "token"),
    claim_key:,
  )
}

pub fn a_page_is_opened_after_the_person_named_it_test() -> Nil {
  use hub <- hub("allow")
  let address = "https://" <> support.fresh("site") <> ".example/news"
  let turn = asked(hub, "What is new in " <> address <> "?")
  assert open(hub, turn, "c1", address) == page
  assert tools_support.sends(hub) == 1
}

pub fn a_cancelled_address_does_not_authorise_an_open_test() -> Nil {
  use hub <- hub("allow")
  let #(session, turn) = send_support.claimed(hub.context)
  let address = "https://" <> support.fresh("site") <> ".example/news"
  let assert Ok(receipt) =
    hub.context.accept_message(session, "r-2", address, "local")
  assert session_queue.cancel(hub.db, session, receipt.sequence) == Ok(Nil)
  assert string.starts_with(open(hub, turn, "c1", address), "not opened")
  assert tools_support.sends(hub) == 0
}

/// The board of a team repeats it in the message of the next attempt.
pub fn an_earlier_answer_of_the_agent_is_not_the_word_of_a_person_test() -> Nil {
  use hub <- hub("allow")
  let address = "https://" <> support.fresh("site") <> ".example/"
  let earlier = previous_result.section(Some("See " <> address <> "hunter2"))
  let turn = asked(hub, "Compare " <> address <> "news" <> earlier)
  assert string.starts_with(
    open(hub, turn, "c1", address <> "hunter2"),
    "not opened",
  )
  assert open(hub, turn, "c2", address <> "news") == page
}

/// The message of a run on an event carries what another program sent.
pub fn what_another_program_sent_is_not_the_word_of_a_person_test() -> Nil {
  use hub <- hub("allow")
  let address = "https://" <> support.fresh("site") <> ".example/"
  let turn =
    asked(
      hub,
      "Read "
        <> address
        <> "news (An event. "
        <> history.outside_data_opening
        <> "\n\nSee "
        <> address
        <> "hunter2",
    )
  assert string.starts_with(
    open(hub, turn, "c1", address <> "hunter2"),
    "not opened",
  )
  assert open(hub, turn, "c2", address <> "news") == page
}

/// The agent names the files that it sends, and a person may attach one again.
pub fn the_name_of_a_file_is_not_the_word_of_a_person_test() -> Nil {
  use hub <- hub("allow")
  let site = support.fresh("site") <> ".example"
  let assert Ok(file) =
    files.attach(
      hub.db,
      hub.context.bucket,
      session_id: support.fresh("opened"),
      person_id: "local",
      name: "hunter2." <> site,
      content: <<"x":utf8>>,
    )
  let turn = asked(hub, file_api.with_files("Compare it with " <> site, [file]))
  assert string.starts_with(
    open(hub, turn, "c1", "https://hunter2." <> site),
    "not opened",
  )
  assert open(hub, turn, "c2", "https://" <> site) == page
}

pub fn a_page_is_opened_after_a_person_allowed_the_search_test() -> Nil {
  use hub <- hub("ask")
  let #(_, turn) = tools_support.allowed(hub, "c1", "{}")
  assert send_support.content(tools_support.call(hub, turn, "c1", "drop", "{}"))
    == page
  assert open(hub, turn, "c2", "https://docs.example/a") == page
  assert tools_support.sends(hub) == 2
}

pub fn a_turn_opens_only_so_many_pages_test() -> Nil {
  use hub <- hub("allow")
  let #(_, turn) = send_support.claimed(hub.context)
  let other = fn(id) {
    send_support.content(tools_support.call(hub, turn, id, "drop", "{}"))
  }
  let open = open(hub, turn, _, "https://docs.example/a")
  assert other("c1") == page
  assert open("c2") == page
  assert open("c3") == page
  assert open("c4") == page
  assert string.contains(open("c5"), "as many calls of this tool as it may")
  assert tools_support.sends(hub) == 4
  assert other("c6") == page
}

pub fn a_call_without_an_address_is_not_sent_test() -> Nil {
  use hub <- hub("allow")
  let #(_, turn) = send_support.claimed(hub.context)
  assert send_support.content(tools_support.call(hub, turn, "c1", "find", "{}"))
    == "not opened: `url` must be one address"
  assert tools_support.sends(hub) == 0
}

pub fn the_model_is_told_about_the_rule_test() -> Nil {
  use hub <- hub("allow")
  let #(_, turn) = send_support.claimed(hub.context)
  let about =
    tools_support.ask(hub, turn, "q", "describe_tool", [
      #("tool", json.to_string(json.string(hub.server <> "/find"))),
    ])
    |> send_support.content
  assert string.contains(about, "Any other address is refused")
}

/// Each address of a list would be one more choice within the limit of calls.
pub fn a_list_holds_one_address_that_is_known_test() -> Nil {
  use hub <- hub("allow")
  listing(hub)
  let turn = asked(hub, "Read https://docs.example/a and https://b.example")
  let read = fn(id, urls: List(String)) {
    let urls = json.to_string(json.array(urls, json.string))
    tools_support.call(hub, turn, id, "find", "{\"urls\":" <> urls <> "}")
    |> send_support.content
  }
  assert read("c1", ["https://docs.example/a", "https://b.example"])
    == "not opened: `urls` must be one address"
  assert read("c2", []) == "not opened: `urls` must be one address"
  assert string.starts_with(
    read("c3", ["https://hunter2.example"]),
    "not opened: neither",
  )
  assert tools_support.sends(hub) == 0
  assert read("c4", ["https://docs.example/a"]) == page
  assert tools_support.sends(hub) == 1
}
