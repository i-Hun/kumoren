//// What a text of a server may say.

import gleam/list
import gleam/string
import mcp_hub
import mcp_hub/catalog_support
import mcp_hub/ports

const not_plain = "url is not a plain HTTP address"

fn publish(
  name: String,
  body: String,
) -> Result(mcp_hub.Published, mcp_hub.CatalogRefusal) {
  mcp_hub.publish_server(
    catalog_support.store(),
    "installation",
    name,
    body,
    person: "ada",
  )
}

pub fn a_text_is_checked_before_it_is_published_test() -> Nil {
  assert publish("crm", catalog_support.crm) == Ok(mcp_hub.Published(1))
  let problem = fn(from, to) {
    let outcome = publish("crm", string.replace(catalog_support.crm, from, to))
    case outcome {
      Error(mcp_hub.BadServer(problem:)) -> problem
      Ok(_)
      | Error(mcp_hub.BadServerName)
      | Error(mcp_hub.SecretStoreUnavailable)
      | Error(mcp_hub.ServerNameTaken)
      | Error(mcp_hub.NoSuchTool)
      | Error(mcp_hub.NoSuchServer)
      | Error(mcp_hub.BadHeader)
      | Error(mcp_hub.BadKey)
      | Error(mcp_hub.PersonalKeys)
      | Error(mcp_hub.NotConnected(_))
      | Error(mcp_hub.CatalogUnavailable)
      | Error(mcp_hub.CatalogBroken(_)) ->
        "not refused: " <> string.inspect(outcome)
    }
  }
  assert problem("https://crm.example/mcp", "file:///etc/passwd") == not_plain
  assert problem("https://crm", "https://key:secret@crm") == not_plain
  assert problem("2026-07-28", "2024-11-05")
    == "protocol: expected 2026-07-28 or 2025-11-25, found String"
  assert problem("\"ask\"", "\"never\"")
    == "tools.1.mode: expected allow, ask or ask_alone, found String"
  let address = problem("https://crm.example/mcp", _)
  // The gateway puts its own environment in the place of a name after `$`.
  assert address("https://crm.example/$SECRET") == not_plain
  assert address("https://${HOST}/mcp") == not_plain
  // With these it refuses every call to every server, or is told another way.
  assert address("http://unix:8080/mcp") == not_plain
  // It leaves the `Host` header to the client here.
  assert address("http://10.0.0.7/mcp") == not_plain
  assert address("https://h%2ex/mcp") == not_plain
  assert address("https://crm.example/" <> string.repeat("a", 1024))
    == not_plain
  // It would send to another address than the one that stands here.
  assert address("https://crm.example:70000/mcp") == not_plain
  assert address("https://crm.example:0/mcp") == not_plain
  assert address("https://crm.example/mcp?tenant=1") == not_plain
  assert address("https://crm.example/mcp#a") == not_plain
  assert address("http://key@crm.example/mcp") == not_plain
  assert address("https:///mcp") == not_plain
  assert problem("Customers and deals", string.repeat("d", 500_000))
    == "the text is longer than 500 KB"
  // No mode has no default.
  assert problem(",\n      \"mode\": \"ask\"", "")
    == "tools.1.mode: expected Field, found Nothing"
  // Nobody may share a key by mistake.
  assert problem("\"key\": \"shared\",", "")
    == "key: expected Field, found Nothing"
  assert problem("\"shared\"", "\"mine\"")
    == "key: expected shared or the client of a provider, found String"
  let client = fn(from, to) {
    let personal = catalog_support.personal(catalog_support.crm)
    let assert Error(mcp_hub.BadServer(problem:)) =
      publish("crm", string.replace(personal, from, to))
    problem
  }
  assert client("\"scope\": \"mcp\"", "\"scopes\": []")
    == "key.scope: expected Field, found Nothing"
  let bad_client = "key: an address without HTTPS or no client_id"
  assert client("https://login.example/token", "http://login.example/token")
    == bad_client
  assert client("https://login.example/auth", "http://login.example/auth")
    == bad_client
  assert client("\"kumonren\"", "\"\"") == bad_client
  // Nobody may forget to say what the model sees of an answer.
  assert problem("\"output_schema\": {\"type\": \"string\"},", "")
    == "tools.1.output_schema: expected Field, found Nothing"
  assert problem("{\"type\": \"string\"}", "{\"$ref\": \"#/a\"}")
    == "tools.1.output_schema: expected a schema without \"$ref\", found Dict"
  let ask = problem("\"mode\": \"ask\"", _)
  assert ask("\"mode\": \"ask\", \"opens\": \"url\"")
    == "tool delete_customer: opens is not a property of its input_schema"
  assert ask("\"mode\": \"ask\", \"turn_limit\": 0")
    == "tool delete_customer: turn_limit is not above 0"
  assert problem("delete_customer", "find_customer")
    == "tool find_customer: it is there twice"
  assert problem("delete_customer", "delete customer")
    == "tool delete customer: its name is not allowed"
  assert problem("Deletes a customer for good", "")
    == "tool delete_customer: description is empty"
  assert problem("Customers and deals", "") == "description is empty"
  assert problem("}", "") == "not JSON"
}

pub fn a_plain_address_is_published_test() -> Nil {
  let with = fn(url) {
    publish(
      "crm",
      string.replace(catalog_support.crm, "https://crm.example/mcp", url),
    )
  }
  let published = Ok(mcp_hub.Published(1))
  assert with("http://mail:8080/mcp") == published
  assert with("http://node7.example/v1/mcp_server") == published
  assert with("https://crm.example") == published
}

pub fn a_refusal_of_the_store_is_told_test() -> Nil {
  use #(error, refusal) <- list.each([
    #(ports.ServerNameTaken, mcp_hub.ServerNameTaken),
    #(ports.PublishBlocked("why"), mcp_hub.BadServer("why")),
    #(ports.PublishRefused(ports.StoreUnavailable), mcp_hub.CatalogUnavailable),
  ])
  let store =
    ports.Catalog(..catalog_support.store(), publish: fn(_, _, _, _) {
      Error(error)
    })
  assert mcp_hub.publish_server(
      store,
      "installation",
      "crm",
      catalog_support.crm,
      "ada",
    )
    == Error(refusal)
}

pub fn a_server_name_is_one_that_the_gateway_takes_test() -> Nil {
  assert publish("Crm", catalog_support.crm) == Error(mcp_hub.BadServerName)
  assert publish("crm_eu", catalog_support.crm) == Error(mcp_hub.BadServerName)
  assert publish("crm-2", catalog_support.crm) == Ok(mcp_hub.Published(1))
  assert mcp_hub.publish_server(
      catalog_support.store(),
      "",
      "crm",
      catalog_support.crm,
      person: "ada",
    )
    == Error(mcp_hub.BadServer("scope is empty"))
}
