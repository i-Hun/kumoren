//// One tool of the catalog, for those who may use it.

import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import mcp_calls
import mcp_hub
import mcp_hub/catalog_support
import mcp_hub/describe_tool/handler
import mcp_hub/ports
import mcp_hub/server_text

pub fn a_tool_outside_of_the_scopes_does_not_exist_test() -> Nil {
  let describe = fn(scopes, reference) {
    mcp_hub.describe_tool(catalog_support.store(), scopes:, reference:)
  }
  let absent = Error(mcp_hub.NoSuchTool)
  assert describe(["installation"], "crm/find_customer") == absent
  assert describe(catalog_support.everything, "crm/other") == absent
  assert describe(catalog_support.everything, "nobody/find_customer") == absent
  assert describe(catalog_support.everything, "empty/find_customer") == absent
  assert describe(catalog_support.everything, "find_customer") == absent
  assert describe(catalog_support.everything, "crm/delete_customer/x") == absent
}

pub fn a_description_has_the_whole_schema_test() -> Nil {
  let assert Ok(tool) =
    mcp_hub.describe_tool(
      catalog_support.store(),
      catalog_support.everything,
      "crm/find_customer",
    )
  let assert Ok(output) =
    json.parse(
      "{\"type\":\"object\",\"properties\":{}}",
      mcp_calls.output_schema_decoder(),
    )
  let assert Ok(about) = server_text.read(catalog_support.crm)
  assert tool
    == handler.Description(
      server: "crm",
      name: "find_customer",
      description: "Finds a customer by name",
      input_schema: "{\"type\":\"object\",\"x\":[1,1.5,true,null]}",
      output:,
      mode: mcp_hub.allow,
      protocol: "2026-07-28",
      about:,
      opens: None,
      turn_limit: None,
    )
  let assert Ok(send) =
    mcp_hub.describe_tool(
      catalog_support.store(),
      catalog_support.everything,
      "mail/send",
    )
  assert send.mode == mcp_hub.ask
  assert send.protocol == "2025-11-25"
}

pub fn the_limits_of_a_tool_come_with_it_test() -> Nil {
  let body =
    string.replace(
      catalog_support.crm,
      "\"mode\": \"allow\"",
      "\"mode\": \"allow\", \"opens\": \"url\", \"turn_limit\": 7",
    )
    |> string.replace("\"x\":", "\"properties\": {\"url\": {}}, \"x\":")
  let store =
    ports.Catalog(..catalog_support.store(), body: fn(_) { Ok(Some(body)) })
  let assert Ok(tool) =
    mcp_hub.describe_tool(
      store,
      catalog_support.everything,
      "crm/find_customer",
    )
  assert #(tool.opens, tool.turn_limit) == #(Some("url"), Some(7))
}

pub fn a_tool_that_asks_alone_asks_test() -> Nil {
  let body =
    string.replace(
      catalog_support.crm,
      "\"mode\": \"allow\"",
      "\"mode\": \"ask_alone\"",
    )
  let store =
    ports.Catalog(..catalog_support.store(), body: fn(_) { Ok(Some(body)) })
  let assert Ok(tool) =
    mcp_hub.describe_tool(
      store,
      catalog_support.everything,
      "crm/find_customer",
    )
  assert tool.mode == mcp_hub.ask_alone
}

/// Without questions the mark of a tool has no effect, and with all of them a tool
/// that its text allows still asks nobody.
pub fn a_catalog_asks_only_about_what_it_is_told_to_test() -> Nil {
  let marked = fn(mark) {
    string.replace(
      catalog_support.crm,
      "\"mode\": \"allow\"",
      "\"mode\": \"" <> mark <> "\"",
    )
  }
  use #(mark, wanted) <- list.each([
    // With no question, with those about what stands alone, with all.
    #("allow", [False, False, False]),
    #("ask", [False, False, True]),
    #("ask_alone", [False, True, True]),
  ])
  let store = catalog_support.store_of([#("crm", marked(mark))])
  let asks = [
    fn(_) { False },
    fn(mode) { mode == mcp_hub.ask_alone },
    fn(mode) { mode != mcp_hub.allow },
  ]
  let seen =
    list.map(asks, fn(asks) {
      let assert Ok(tool) =
        mcp_hub.asking(store, fn() {
          Ok(fn(_, mode) {
            case asks(mode) {
              True -> mode
              False -> mcp_hub.allow
            }
          })
        })
        |> mcp_hub.describe_tool(
          catalog_support.everything,
          "crm/find_customer",
        )
      let asks = mcp_hub.asks(tool.mode)
      assert { tool.mode == mcp_hub.ask_alone }
        == { asks && mark == "ask_alone" }
      asks
    })
  assert seen == wanted
}
