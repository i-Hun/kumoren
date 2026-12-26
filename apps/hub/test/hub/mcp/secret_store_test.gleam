//// A key that stays in the secret store, from the command of the operator to
//// the call, against a stand-in of the store on this computer.

import gleam/bytes_tree
import gleam/dict
import gleam/erlang/process
import gleam/http/request.{type Request}
import gleam/http/response
import gleam/int
import gleam/option.{type Option, Some}
import gleam/result
import gleam/string
import hub/company_people
import hub/mcp/operator.{Change, KeepKeyFromStore, PublishServer}
import hub/mcp/settings
import hub/support
import mcp_hub
import mist
import pog
import simplifile

/// A server of 2025-11-25, so that the key shows in what the gateway gets.
const body =
  "{\"url\":\"http://crm/mcp\",\"protocol\":\"2025-11-25\",\"key\":\"shared\",\"description\":\"Customers\",\"tools\":[{\"name\":\"find\",\"description\":\"d\",\"input_schema\":{},\"output_schema\":{\"type\":\"string\"},\"mode\":\"allow\"}]}"

const place = "secret/data/crm#token"

pub fn a_key_is_read_from_the_store_at_each_call_test() -> Nil {
  use db <- support.with_database
  use admin <- company_people.with_administrator(db)
  // The files are what the store and the agent that renews our token hold.
  let secret = "/tmp/" <> support.fresh("secret")
  let token = "/tmp/" <> support.fresh("token")
  let text = "/tmp/" <> support.fresh("server")
  let assert Ok(Nil) = simplifile.write("first-key", to: secret)
  let assert Ok(Nil) = simplifile.write("hub-token\n", to: token)
  let assert Ok(Nil) = simplifile.write(body, to: text)
  let address = store(secret)
  let vault = fn() { settings.vault(env(address, token)) }
  let name = support.fresh("crm")
  let change = fn(change) {
    operator.run(
      db,
      vault,
      operator.Airflows(sign_in: fn(_) { option.None }, resealed: fn(t) { t }),
      Change(admin, "company", name, change),
    )
  }
  let assert Ok(_) = change(PublishServer(text))
  let at = fn(place) { change(KeepKeyFromStore("x-key", place)) }

  let assert Error(problem) = at("secret/data/other#token")
  assert operator.failure_to_string(problem)
    == "there is no secret at secret/data/other, or it was deleted"
  let assert Error(problem) = at("secret/crm#token")
  assert string.starts_with(operator.failure_to_string(problem), "a place is")
  assert at(place)
    == Ok(
      "The key of "
      <> name
      <> " stays in the secret store at "
      <> place
      <> " and goes to http://crm/mcp",
    )

  assert sent(db, vault, name) == Ok("first-key")
  let assert Ok(Nil) = simplifile.write("next-key", to: secret)
  assert sent(db, vault, name) == Ok("next-key")

  let assert Ok(Nil) = simplifile.write("sealed", to: secret)
  assert sent(db, vault, name) == Error(mcp_hub.SecretStoreUnavailable)

  let assert Ok(Nil) = simplifile.write("next-key", to: secret)
  let assert Ok(Nil) = simplifile.write("old-token", to: token)
  assert sent(db, vault, name)
    == Error(mcp_hub.CatalogBroken(
      "the key of server "
      <> name
      <> " cannot be read: the store does not let the token of the hub read secret/data/crm",
    ))
  // A renewed token is in use without a restart.
  let assert Ok(Nil) = simplifile.write("hub-token", to: token)
  assert sent(db, vault, name) == Ok("next-key")

  let assert Ok(Nil) = simplifile.delete(secret)
  let assert Ok(Nil) = simplifile.delete(token)
  let assert Ok(Nil) = simplifile.delete(text)
  Nil
}

pub fn the_store_has_an_address_and_a_token_or_neither_test() -> Nil {
  let read = fn(address, file) {
    settings.vault(env(address, file))
    |> result.replace(Nil)
  }
  let address = settings.store_address_name
  let file = settings.store_token_name
  assert read("", "") == Ok(Nil)
  assert read("https://vault.example:8200", "/t") == Ok(Nil)
  assert read("http://127.0.0.1:8200", "/t") == Ok(Nil)
  assert read("https://vault.example", "") == Error(settings.BadStore(file))
  assert read("", "/t") == Error(settings.BadStore(address))
  // The token would cross the network in clear text.
  assert read("http://vault.example:8200", "/t")
    == Error(settings.BadStore(address))
  assert read("https://vault.example/", "/t")
    == Error(settings.BadStore(address))
  assert read("vault.example", "/t") == Error(settings.BadStore(address))
}

fn env(address: String, file: String) -> fn(String) -> Option(String) {
  let values =
    dict.from_list([
      #("KUMONREN_MCP_SECRET", string.repeat("s", 32)),
      #(settings.store_address_name, address),
      #(settings.store_token_name, file),
    ])
  support.reader(values)
}

/// The key that goes to the gateway with a call of the server.
fn sent(
  db: pog.Connection,
  vault: fn() -> Result(mcp_hub.Vault, settings.SecretError),
  name: String,
) -> Result(String, mcp_hub.CatalogRefusal) {
  let assert Ok(vault) = vault()
  let assert Ok(tool) =
    mcp_hub.describe_tool(
      mcp_hub.catalog(db),
      scopes: ["company"],
      reference: name <> "/find",
    )
  let keys = mcp_hub.keys(db, vault, mcp_hub.ask_provider)
  use key <- result.map(mcp_hub.key_for_gateway(keys, tool, person: "ada"))
  let assert Some(#(_, value)) = key
  // The gateway gets the digest of the place of the server, then the key.
  let assert Ok(#(_, key)) = string.split_once(value, " ")
  key
}

/// Answers like a key-value engine of version 2: what the file holds is the
/// field `token` of `secret/crm`, and the word `sealed` seals the store.
fn store(secret: String) -> String {
  let port = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(received: Request(mist.Connection)) {
      let allowed =
        request.get_header(received, "x-vault-token") == Ok("hub-token")
      let assert Ok(value) = simplifile.read(secret)
      let #(status, reply) = case allowed, received.path, value {
        _, _, "sealed" -> #(503, "{\"errors\":[\"Vault is sealed\"]}")
        False, _, _ -> #(403, "{\"errors\":[\"permission denied\"]}")
        True, "/v1/secret/data/crm", _ -> #(
          200,
          "{\"data\":{\"data\":{\"token\":\"" <> value <> "\"}}}",
        )
        True, _, _ -> #(404, "{\"errors\":[]}")
      }
      response.new(status)
      |> response.set_body(mist.Bytes(bytes_tree.from_string(reply)))
    })
    |> mist.port(0)
    |> mist.bind("127.0.0.1")
    |> mist.after_start(fn(number, _, _) { process.send(port, number) })
    |> mist.start
  let assert Ok(number) = process.receive(port, within: 5000)
  "http://127.0.0.1:" <> int.to_string(number)
}
