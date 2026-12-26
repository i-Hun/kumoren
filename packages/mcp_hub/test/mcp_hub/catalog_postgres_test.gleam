//// The catalog on a real PostgreSQL, with its texts in the registry.

import audit
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import mcp_hub
import mcp_hub/support
import registry

const scope = "team/catalog-test"

fn body(tool: String) -> String {
  "{\"url\":\"http://server/mcp\",\"protocol\":\"2026-07-28\",\"key\":\"shared\",\"description\":\"d\",\"tools\":[{\"name\":\""
  <> tool
  <> "\",\"description\":\"d\",\"input_schema\":{},\"output_schema\":{\"type\":\"string\"},\"mode\":\"allow\"}]}"
}

fn publish(
  catalog: mcp_hub.Catalog,
  name: String,
  tool: String,
) -> Result(mcp_hub.Published, mcp_hub.CatalogRefusal) {
  mcp_hub.publish_server(
    catalog,
    scope:,
    name:,
    body: body(tool),
    person: "ada",
  )
}

fn has(catalog: mcp_hub.Catalog, name: String, tool: String) -> Bool {
  let found = mcp_hub.describe_tool(catalog, [scope], name <> "/" <> tool)
  case found {
    Ok(_) -> True
    Error(mcp_hub.NoSuchTool) -> False
    Error(mcp_hub.BadServerName)
    | Error(mcp_hub.BadServer(_))
    | Error(mcp_hub.ServerNameTaken)
    | Error(mcp_hub.NoSuchServer)
    | Error(mcp_hub.BadHeader)
    | Error(mcp_hub.BadKey)
    | Error(mcp_hub.PersonalKeys)
    | Error(mcp_hub.NotConnected(_))
    | Error(mcp_hub.CatalogUnavailable)
    | Error(mcp_hub.CatalogBroken(_))
    | Error(mcp_hub.SecretStoreUnavailable) -> panic as string.inspect(found)
  }
}

pub fn the_last_published_text_is_in_use_test() -> Nil {
  use _, db <- support.with_store
  let catalog = mcp_hub.catalog(db)
  let name = support.fresh_name()
  assert !has(catalog, name, "one")
  assert publish(catalog, name, "one") == Ok(mcp_hub.Published(1))
  assert has(catalog, name, "one")
  assert publish(catalog, name, "one") == Ok(mcp_hub.Unchanged(1))
  assert publish(catalog, name, "two") == Ok(mcp_hub.Published(2))
  assert !has(catalog, name, "one")
  assert has(catalog, name, "two")
  // A rollback in the registry is a rollback here.
  let record = registry.Record(scope:, kind: registry.McpServer, name:)
  let assert Ok(registry.Done) =
    registry.move_label(
      registry.postgres(db),
      scopes: [scope],
      record:,
      label: "current",
      version: 1,
      seen: 2,
      person: "ada",
    )
  assert has(catalog, name, "one")
  assert publish(catalog, name, "two") == Ok(mcp_hub.Published(3))
}

pub fn other_work_in_the_registry_is_respected_test() -> Nil {
  use _, db <- support.with_store
  let catalog = mcp_hub.catalog(db)
  let name = support.fresh_name()
  let assert Ok(_) = publish(catalog, name, "one")
  let record = registry.Record(scope:, kind: registry.McpServer, name:)
  let versions = registry.postgres(db)
  assert publish(catalog, name, "two") == Ok(mcp_hub.Published(2))
  // The moves of another label say nothing about the version in use.
  list.each([#(1, 0), #(2, 1), #(1, 2)], fn(move) {
    let assert Ok(_) =
      registry.move_label(
        versions,
        scopes: [scope],
        record:,
        label: "tested",
        version: move.0,
        seen: move.1,
        person: "bob",
      )
  })
  assert publish(catalog, name, "three") == Ok(mcp_hub.Published(3))
  let assert Ok(history) = registry.read_history(versions, [scope], record)
  assert list.all(history.versions, fn(version) { version.author == "ada" })
  let assert Ok(_) =
    registry.save_draft(
      versions,
      scopes: [scope],
      record:,
      version: 4,
      body: "a draft",
      seen: None,
      person: "bob",
    )
  assert publish(catalog, name, "four")
    == Error(mcp_hub.BadServer(
      "version 4 in the registry waits to be published or rejected",
    ))
  assert has(catalog, name, "three")
}

pub fn a_name_belongs_to_one_scope_test() -> Nil {
  use _, db <- support.with_store
  let catalog = mcp_hub.catalog(db)
  let name = support.fresh_name()
  let assert Ok(_) = publish(catalog, name, "one")
  assert mcp_hub.publish_server(catalog, "team/other", name, body("x"), "eve")
    == Error(mcp_hub.ServerNameTaken)
  assert has(catalog, name, "one")
  assert mcp_hub.describe_tool(catalog, ["team/other"], name <> "/one")
    == Error(mcp_hub.NoSuchTool)
}

pub fn a_server_that_is_off_is_absent_test() -> Nil {
  use _, db <- support.with_store
  let catalog = mcp_hub.catalog(db)
  let name = support.fresh_name()
  let routed = fn() {
    let assert Ok(routes) = mcp_hub.routes(catalog, fn(_) { Nil })
    list.contains(routes, #(name, "http://server/mcp"))
  }
  assert mcp_hub.switch_server(catalog, scope, name, mcp_hub.off, "ada")
    == Error(mcp_hub.NoSuchServer)
  let assert Ok(_) = publish(catalog, name, "one")
  assert routed()
  assert mcp_hub.switch_server(catalog, scope, name, mcp_hub.off, "ada")
    == Ok(Nil)
  assert !routed()
  assert !has(catalog, name, "one")
  // A new version does not switch it on.
  let assert Ok(_) = publish(catalog, name, "two")
  assert !has(catalog, name, "two")
  assert mcp_hub.switch_server(catalog, "team/other", name, mcp_hub.on, "eve")
    == Error(mcp_hub.NoSuchServer)
  assert !has(catalog, name, "two")
  assert mcp_hub.switch_server(catalog, scope, name, mcp_hub.on, "ada")
    == Ok(Nil)
  assert has(catalog, name, "two")
}

pub fn a_switch_is_in_the_action_log_once_test() -> Nil {
  use _, db <- support.with_store
  let catalog = mcp_hub.catalog(db)
  // The log of this scope alone.
  let scope = "team/" <> support.fresh_name()
  let name = support.fresh_name()
  let assert Ok(_) =
    mcp_hub.publish_server(catalog, scope, name, body("one"), "ada")
  let switch = mcp_hub.switch_server(catalog, scope, name, _, "bob")
  assert switch(mcp_hub.on) == Ok(Nil)
  assert switch(mcp_hub.off) == Ok(Nil)
  assert switch(mcp_hub.off) == Ok(Nil)
  assert switch(mcp_hub.on) == Ok(Nil)
  let assert Ok(actions) = audit.actions(db, after: 0, limit: 100_000)
  assert list.filter_map(actions, fn(recorded) {
      let audit.Action(actor:, name: action, target:, facts:, ..) =
        recorded.action
      case target == scope && string.starts_with(action, "mcp.") {
        True -> Ok(#(actor, action, dict.get(facts, "server")))
        False -> Error(Nil)
      }
    })
    == [
      #(audit.Person("bob"), "mcp.server_off", Ok(audit.Code(name))),
      #(audit.Person("bob"), "mcp.server_on", Ok(audit.Code(name))),
    ]
}

pub fn a_restore_switches_every_server_off_test() -> Nil {
  use _, db <- support.with_store
  let catalog = mcp_hub.catalog(db)
  let scope = "team/" <> support.fresh_name()
  let #(on, off) = #(support.fresh_name(), support.fresh_name())
  list.each([on, off], fn(name) {
    let assert Ok(_) =
      mcp_hub.publish_server(catalog, scope, name, body("one"), "ada")
  })
  let switch = fn(name, to) {
    mcp_hub.switch_server(catalog, scope, name, to, "bob")
  }
  assert switch(off, mcp_hub.off) == Ok(Nil)
  // Other tests may have left servers that are on.
  let found = fn(name) {
    mcp_hub.describe_tool(catalog, [scope], name <> "/one") |> result.is_ok
  }
  assert found(on)
  let assert Ok(count) = catalog.switch_all_off()
  assert count >= 1
  assert !found(on)
  assert mcp_hub.routes(catalog, fn(_) { Nil }) == Ok([])
  assert catalog.switch_all_off() == Ok(0)
  // Only a server that was on is in the action log.
  let assert Ok(actions) = audit.actions(db, after: 0, limit: 100_000)
  assert list.filter_map(actions, fn(recorded) {
      let audit.Action(actor:, name:, target:, facts:, ..) = recorded.action
      case target == scope && actor == audit.Installation {
        True -> Ok(#(name, dict.get(facts, "server")))
        False -> Error(Nil)
      }
    })
    == [#("mcp.server_off", Ok(audit.Code(on)))]
  assert switch(on, mcp_hub.on) == Ok(Nil)
  assert found(on)
}

pub fn versions_published_at_once_do_not_mix_test() -> Nil {
  use _, db <- support.with_store
  let catalog = mcp_hub.catalog(db)
  let name = support.fresh_name()
  let published =
    int.range(from: 1, to: 9, with: [], run: list.prepend)
    |> list.map(fn(number) {
      fn() { publish(catalog, name, "tool" <> int.to_string(number)) }
    })
    |> support.at_once
  let versions =
    list.filter_map(published, fn(outcome) {
      case outcome {
        Ok(mcp_hub.Published(version)) -> Ok(version)
        Ok(mcp_hub.Unchanged(_)) | Error(_) -> Error(Nil)
      }
    })
  assert list.sort(versions, int.compare) == [1, 2, 3, 4, 5, 6, 7, 8]
}

pub fn a_server_limited_to_teams_is_absent_for_the_others_test() -> Nil {
  use _, db <- support.with_store
  let catalog = mcp_hub.catalog(db)
  let scope = "team/" <> support.fresh_name()
  let name = support.fresh_name()
  let publish = fn(audience, tool) {
    mcp_hub.publish_server_for(
      catalog,
      scope:,
      name:,
      body: body(tool),
      audience:,
      person: "ada",
    )
  }
  let found = fn(scopes) {
    mcp_hub.describe_tool(catalog, scopes, name <> "/one") |> result.is_ok
  }
  let limited = mcp_hub.only_teams(["team/sales", "team/support"])
  assert publish(limited, "one") == Ok(mcp_hub.Published(1))
  assert found([scope, "team/sales"])
  assert found([scope, "team/support"])
  assert !found([scope, "team/other"])
  assert !found([scope])
  // A team alone is not enough: the server belongs to its scope.
  assert !found(["team/sales"])
  // The operator's command leaves who may use it as it is.
  assert mcp_hub.publish_server(catalog, scope, name, body("one"), "ada")
    == Ok(mcp_hub.Unchanged(1))
  assert !found([scope])
  // The same text for others is no new version.
  assert publish(mcp_hub.everybody, "one") == Ok(mcp_hub.Unchanged(1))
  assert found([scope])
  assert publish(mcp_hub.everybody, "one") == Ok(mcp_hub.Unchanged(1))
  assert publish(mcp_hub.only_teams([]), "one")
    == Error(mcp_hub.BadServer("no team is named"))
  let assert Ok(actions) = audit.actions(db, after: 0, limit: 100_000)
  assert list.filter_map(actions, fn(recorded) {
      let audit.Action(name: action, target:, facts:, ..) = recorded.action
      case target == scope && string.starts_with(action, "mcp.server_for") {
        True -> Ok(#(action, dict.get(facts, "team_2")))
        False -> Error(Nil)
      }
    })
    == [
      #("mcp.server_for_teams", Ok(audit.Code("team/support"))),
      #("mcp.server_for_everybody", Error(Nil)),
    ]
}

pub fn every_server_of_a_scope_is_listed_without_its_key_test() -> Nil {
  use _, db <- support.with_store
  let catalog = mcp_hub.catalog(db)
  let assert Ok(vault) = mcp_hub.vault(string.repeat("s", 32))
  let keys = mcp_hub.keys(db, vault, mcp_hub.ask_provider)
  let scope = "team/" <> support.fresh_name()
  let name = support.fresh_name()
  let assert Ok(_) =
    mcp_hub.publish_server_for(
      catalog,
      scope:,
      name:,
      body: body("one"),
      audience: mcp_hub.only_teams(["team/sales"]),
      person: "ada",
    )
  let assert Ok(_) =
    mcp_hub.keep_server_key(
      catalog,
      keys,
      scope:,
      server: name,
      header: "authorization",
      value: "Bearer hidden",
      person: "ada",
    )
  let assert Ok(Nil) =
    mcp_hub.switch_server(catalog, scope, name, mcp_hub.off, "ada")
  let assert Ok([server]) = mcp_hub.servers_of(catalog, keys, scope:)
  assert server.name == name
  assert server.switch == mcp_hub.off
  assert mcp_hub.teams_of(server.audience) == ["team/sales"]
  assert server.text == Some(body("one"))
  assert server.key_header == Some("authorization")
  assert !string.contains(string.inspect(server), "hidden")
}
