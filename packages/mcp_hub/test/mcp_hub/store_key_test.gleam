//// A shared key that stays in the secret store of the company (ADR-0114).

import gleam/bit_array
import gleam/erlang/process
import gleam/list
import gleam/option.{type Option, Some}
import gleam/result
import gleam/string
import mcp_hub
import mcp_hub/catalog.{Entry, Everybody}
import mcp_hub/catalog_support
import mcp_hub/ports
import mcp_hub/reseal_keys/handler.{Stored}
import mcp_hub/secret_store.{Away, Unfit}
import mcp_hub/secret_store/http
import mcp_hub/server_key
import mcp_hub/vault.{type Sealed, Sealed}
import simplifile

const mail = "http://mail:8080/mcp"

const place = "secret/data/mail#token"

/// The keys of `catalog_support`, but the shared one is at `place` and the store
/// answers `answer`.
fn in_store(answer: Result(String, secret_store.Failure)) -> mcp_hub.Keys {
  let vault =
    vault.reading_from(catalog_support.vault(), fn(at) {
      assert at == place
      answer
    })
  let assert Ok(sealed) =
    vault.seal(
      vault,
      "mail",
      vault.Everybody,
      vault.personal_header,
      mail,
      vault.stored_at(place),
    )
  ports.Keys(..catalog_support.keys(mail), vault:, find: fn(_, _) {
    Ok(Some(sealed))
  })
}

fn read(
  keys: mcp_hub.Keys,
) -> Result(Option(#(String, String)), mcp_hub.CatalogRefusal) {
  let assert Ok(tool) =
    mcp_hub.describe_tool(
      catalog_support.store(),
      catalog_support.everything,
      "mail/send",
    )
  mcp_hub.key_for_gateway(keys, tool, person: "ada")
}

pub fn the_call_carries_what_the_store_holds_now_test() -> Nil {
  assert read(in_store(Ok("Bearer new")))
    == read(
      ports.Keys(..catalog_support.keys(mail), find: fn(_, _) {
        vault.seal(
          catalog_support.vault(),
          "mail",
          vault.Everybody,
          vault.personal_header,
          mail,
          "Bearer new",
        )
        |> result.map(Some)
        |> result.replace_error(ports.StoreUnavailable)
      }),
    )
}

pub fn a_store_that_is_away_is_not_the_database_that_is_away_test() -> Nil {
  assert read(in_store(Error(Away))) == Error(mcp_hub.SecretStoreUnavailable)
}

pub fn what_the_store_cannot_give_is_said_test() -> Nil {
  let broken = fn(why) {
    Error(mcp_hub.CatalogBroken(
      "the key of server mail cannot be read: " <> why,
    ))
  }
  assert read(in_store(Error(Unfit("there is no secret there"))))
    == broken("there is no secret there")
  // A line break would add a header.
  let assert Error(mcp_hub.CatalogBroken(detail:)) =
    read(in_store(Ok("key\r\nx-other: 1")))
  assert string.contains(detail, "is no key")
  assert !string.contains(detail, "x-other")
}

pub fn without_a_store_such_a_key_stays_closed_test() -> Nil {
  let keys = in_store(Ok("Bearer k"))
  let keys = ports.Keys(..keys, vault: catalog_support.vault())
  let assert Error(mcp_hub.CatalogBroken(detail:)) = read(keys)
  assert string.contains(detail, "no secret store is set up")
}

/// Whoever signs in cannot make the hub read the store.
pub fn what_a_person_got_is_never_a_place_test() -> Nil {
  let vault =
    vault.reading_from(catalog_support.vault(), fn(_) {
      panic as "the store was asked"
    })
  let assert Ok(sealed) =
    vault.seal(
      vault,
      "mail",
      vault.Person("ada"),
      vault.personal_header,
      mail,
      vault.stored_at(place),
    )
  let keys =
    ports.Keys(..catalog_support.keys(mail), vault:, find: fn(_, _) {
      Ok(Some(sealed))
    })
  assert server_key.grant(keys, "mail", mail, "ada")
    == Error(server_key.defect("mail", "is not a grant"))
}

type Why {
  Why(reason: String)
}

type NothingKept {
  NothingKept
}

/// Keeps what comes, and gives it to the test.
fn keep(
  answer: Result(String, secret_store.Failure),
  at: String,
) -> #(Result(String, Why), Result(Sealed, NothingKept)) {
  let kept = process.new_subject()
  let keys =
    ports.Keys(
      ..catalog_support.keys("http://not-used"),
      vault: vault.reading_from(catalog_support.vault(), fn(at) {
        use _ <- result.try(secret_store.place(at))
        answer
      }),
      keep: fn(sealed, _, _, _) {
        process.send(kept, sealed)
        Ok(Nil)
      },
    )
  let outcome =
    mcp_hub.store_keys.keep(
      catalog_support.store(),
      keys,
      "team/sales",
      "crm",
      "Authorization",
      at,
      "ada",
    )
    |> result.map_error(fn(not_kept) { Why(not_kept.reason) })
  #(outcome, process.receive(kept, 0) |> result.replace_error(NothingKept))
}

pub fn the_place_is_sealed_and_no_copy_of_the_key_test() -> Nil {
  let assert #(Ok("https://crm.example/mcp"), Ok(sealed)) =
    keep(Ok("Bearer s3cret"), place)
  assert vault.open(catalog_support.vault(), sealed)
    == Ok(vault.stored_at(place))
  let Sealed(bytes:, ..) = sealed
  assert !holds(bytes, "s3cret")
  assert !holds(bytes, "secret/data")
}

pub fn nothing_is_kept_without_a_key_in_the_store_test() -> Nil {
  assert keep(Error(Away), place)
    == #(Error(Why("the secret store does not answer")), Error(NothingKept))
  assert keep(Error(Unfit("gone")), place)
    == #(Error(Why("gone")), Error(NothingKept))
  let assert #(Error(Why(why)), Error(NothingKept)) =
    keep(Ok("k"), "secret/crm#token")
  assert string.starts_with(why, "a place is")
}

fn holds(bytes: BitArray, text: String) -> Bool {
  let size = bit_array.byte_size(<<text:utf8>>)
  case bit_array.slice(bytes, 0, size), bytes {
    Ok(found), _ if found == <<text:utf8>> -> True
    _, <<_, rest:bits>> -> holds(rest, text)
    _, _ -> False
  }
}

pub fn a_new_secret_of_the_hub_seals_the_place_again_test() -> Nil {
  let assert Ok(old) = vault.vault(string.repeat("o", 32))
  let assert Ok(new) = vault.vault(string.repeat("n", 32))
  let assert Ok(both) = vault.accepting(new, string.repeat("o", 32))
  let assert Ok(sealed) =
    vault.seal(
      old,
      "crm",
      vault.Everybody,
      "x-key",
      "https://crm.example/mcp",
      vault.stored_at(place),
    )
  let written = process.new_subject()
  let store =
    handler.Store(
      all: fn() { Ok([Stored(sealed, Entry("crm", "company", Everybody))]) },
      replace: fn(_, next) {
        process.send(written, next)
        Ok(True)
      },
    )
  // The run does not ask the store: this vault has none.
  let assert Ok(_) = handler.handle(store, both, fn(token) { token })
  let assert Ok(next) = process.receive(written, 0)
  assert vault.open(new, next) == Ok(vault.stored_at(place))
}

pub fn a_place_is_a_path_of_the_engine_and_a_field_test() -> Nil {
  assert secret_store.place("secret/data/crm/prod#api_key")
    == Ok(secret_store.Place("secret/data/crm/prod", "api_key"))
  assert secret_store.place("kv/team/data/crm#token")
    == Ok(secret_store.Place("kv/team/data/crm", "token"))
  use wrong <- list.each([
    "", "secret/data/crm", "secret/data/crm#", "secret/crm#token",
    "data/crm#token", "/secret/data/crm#token", "secret/data/crm/#token",
    "secret/data/../sys#token", "secret/data/crm?version=1#token",
    "secret/data/a b#token", "secret/data/crm#a#b",
  ])
  let assert Error(Unfit(_)) = secret_store.place(wrong)
  Nil
}

fn answer(status: Int, body: String) -> Result(String, secret_store.Failure) {
  http.read(status, <<body:utf8>>, "secret/data/crm", "token")
}

pub fn an_answer_of_the_store_is_a_key_a_wait_or_a_fault_test() -> Nil {
  assert answer(200, "{\"data\":{\"data\":{\"token\":\"k\"}}}") == Ok("k")
  use status <- list.each([408, 429, 500, 502, 503])
  assert answer(status, "") == Error(Away)
}

pub fn a_fault_repeats_nothing_of_the_answer_test() -> Nil {
  assert answer(200, "{\"data\":{\"data\":{\"other\":\"s3cret\"}}}")
    == Error(Unfit("secret/data/crm has no text field token"))
  assert answer(404, "{\"errors\":[]}")
    == Error(Unfit("there is no secret at secret/data/crm, or it was deleted"))
  assert answer(403, "s3cret")
    == Error(Unfit(
      "the store does not let the token of the hub read secret/data/crm",
    ))
  assert answer(307, "")
    == Error(Unfit("the store answers 307 for secret/data/crm"))
}

pub fn no_answer_is_a_wait_and_no_token_is_a_fault_test() -> Nil {
  let file = "/tmp/kumonren-store-token-test"
  let assert Ok(Nil) = simplifile.write("t\n", to: file)
  let read = http.reader("http://127.0.0.1:1", file)
  assert read(place) == Error(Away)
  let assert Ok(Nil) = simplifile.delete(file)
  assert read(place)
    == Error(Unfit("the file with the token of the hub holds none"))
}
