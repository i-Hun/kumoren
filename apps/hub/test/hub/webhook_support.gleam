//// Programs that hear of their turns: a hub with these settings, and a program
//// that speaks real HTTP on this computer.

import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process.{type Subject}
import gleam/http.{Delete, Get, Put}
import gleam/http/request.{type Request as HttpRequest}
import gleam/http/response
import gleam/int
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import hub/config
import hub/context.{type Context, Context}
import hub/support
import mist
import pog
import webhooks.{type Settings, Settings}
import wisp.{type Request}
import wisp/simulate

pub const url = "https://hooks.example.com/in"

/// What the program got.
pub type Got {
  Got(headers: List(#(String, String)), body: String)
}

pub fn settings(hosts: String) -> Settings {
  let assert Ok(hosts) = webhooks.read_hosts(hosts)
  Settings(hosts:, secret: "a secret of the hub, 32 characters")
}

/// `support.hub` for these hosts.
pub fn hub(db: pog.Connection, hosts: String) -> Context {
  let webhooks = Some(settings(hosts))
  let config = config.Config(..support.configuration(), webhooks:)
  let assert Ok(Nil) = context.set_budget(db, config)
  let context = Context(..context.build(db, config, None), claim_seconds: 900)
  support.drain(context)
  context
}

/// A program that answers with this status. The answer is its host with the port.
pub fn program(got: Subject(Got), status: Int) -> String {
  let port = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(received: HttpRequest(mist.Connection)) {
      let assert Ok(read) = mist.read_body(received, 10_000)
      let assert Ok(body) = bit_array.to_string(read.body)
      process.send(got, Got(headers: received.headers, body:))
      response.new(status)
      |> response.set_header("location", "/elsewhere")
      |> response.set_body(mist.Bytes(bytes_tree.new()))
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(number, _, _) { process.send(port, number) })
    |> mist.start
  let assert Ok(number) = process.receive(port, within: 5000)
  "127.0.0.1:" <> int.to_string(number)
}

fn call(method: http.Method, key_id: String) -> Request {
  simulate.request(method, "/api/v1/keys/" <> key_id <> "/notifications")
  |> simulate.header("authorization", "Bearer " <> support.access_token)
}

pub fn read(key_id: String) -> Request {
  call(Get, key_id)
}

pub fn turn_on(key_id: String, url: String) -> Request {
  call(Put, key_id)
  |> simulate.json_body(json.object([#("url", json.string(url))]))
}

pub fn turn_off(key_id: String) -> Request {
  call(Delete, key_id)
}

/// The event, the conversation and the turn of each notice of a key.
pub fn told(
  context: Context,
  key_id: String,
) -> List(#(String, String, String)) {
  let assert Ok(listed) = webhooks.after(context.db, owner: key_id, number: 0)
  list.filter_map(listed, fn(one) {
    case one.about {
      webhooks.OfTurn(turn_id:, conversation:, ..) ->
        Ok(#(one.event, conversation, turn_id))
      webhooks.OfCard(..) -> Error(Nil)
    }
  })
}

/// The event, the task and the attempt of each notice about a card.
pub fn told_of_cards(
  context: Context,
  key_id: String,
) -> List(#(String, String, Int)) {
  let assert Ok(listed) = webhooks.after(context.db, owner: key_id, number: 0)
  list.filter_map(listed, fn(one) {
    case one.about {
      webhooks.OfCard(task_id:, revision:, ..) ->
        Ok(#(one.event, task_id, revision))
      webhooks.OfTurn(..) -> Error(Nil)
    }
  })
}
