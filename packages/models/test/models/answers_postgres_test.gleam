//// The saved answers on a real PostgreSQL. `DATABASE_URL` must point at a
//// disposable database with every migration applied.

import envoy
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import model_erasure
import models
import models/domain
import models/ports
import models/sql
import pog
import storage

fn with_db(run: fn(pog.Connection) -> Nil) -> Nil {
  let assert Ok(url) = envoy.get("DATABASE_URL")
  let assert Ok(config) =
    storage.pool(process.new_name("models_answers_test_pool"), url, 4)
  let assert Ok(started) = pog.start(config)
  run(started.data)
}

fn fresh(prefix: String) -> String {
  prefix <> "-" <> int.to_string(int.random(1_000_000_000))
}

fn answer(output: String) -> ports.SavedAnswer {
  ports.SavedAnswer(
    input_digest: "digest",
    model: "model-a",
    output: output,
    input_tokens: 5,
    output_tokens: 7,
    cache: domain.no_cache,
    input_bytes: 0,
    route: "model-a",
  )
}

fn at_once(jobs: List(fn() -> a)) -> List(a) {
  let inbox: Subject(a) = process.new_subject()
  list.each(jobs, fn(job) { process.spawn(fn() { process.send(inbox, job()) }) })
  list.map(jobs, fn(_) {
    let assert Ok(value) = process.receive(inbox, within: 20_000)
    value
  })
}

fn refused_change(
  db: pog.Connection,
  change: fn(pog.Connection) -> Result(pog.Returned(Nil), pog.QueryError),
) -> storage.Failure {
  let assert Error(failure) =
    storage.transaction(db, on_failure: fn(failure) { failure }, run: fn(tx) {
      change(tx)
      |> result.map(fn(_) { Nil })
      |> result.map_error(storage.failure)
    })
  failure
}

pub fn saved_answers_are_found_by_request_id_test() -> Nil {
  use db <- with_db
  let store = models.postgres(db)
  let id = fresh("r")
  assert store.find(id) == Ok(None)
  assert store.save(id, answer("hi")) == Ok(Nil)
  assert store.find(id) == Ok(Some(answer("hi")))
  assert store.find(fresh("r")) == Ok(None)
}

pub fn last_input_finds_a_retry_by_route_not_provider_model_test() -> Nil {
  use db <- with_db
  let store = models.postgres(db)
  let id = fresh("r")
  let retry = ports.SavedAnswer(..answer("hi"), route: "chat", input_bytes: 42)
  assert store.save(id <> "/2", retry) == Ok(Nil)
  assert models.last_input(db, id, "chat") == Ok(Some(#(5, 42)))
  assert models.last_input(db, id, "model-a") == Ok(None)
}

pub fn last_input_uses_the_newest_measured_answer_of_the_route_test() -> Nil {
  use db <- with_db
  let store = models.postgres(db)
  let id = fresh("r")
  let first = ports.SavedAnswer(..answer("first"), input_bytes: 40)
  let latest = ports.SavedAnswer(..first, input_tokens: 8, input_bytes: 64)
  let other = ports.SavedAnswer(..first, route: "model-b")
  assert store.save(id <> "/2", first) == Ok(Nil)
  assert store.save(id, latest) == Ok(Nil)
  assert store.save(id <> "/3", other) == Ok(Nil)
  assert store.save(id <> "/4", answer("unmeasured")) == Ok(Nil)
  assert models.last_input(db, id, "model-a") == Ok(Some(#(8, 64)))
}

/// An answer never changes: a second write under the same request id fails.
pub fn a_saved_answer_cannot_be_replaced_test() -> Nil {
  use db <- with_db
  let store = models.postgres(db)
  let id = fresh("r")
  assert store.save(id, answer("first")) == Ok(Nil)
  assert store.save(id, answer("second"))
    == Error(ports.AnswersFailed(detail: "constraint answer_pkey"))
  assert store.find(id) == Ok(Some(answer("first")))
}

pub fn the_answer_table_is_append_only_test() -> Nil {
  use db <- with_db
  let store = models.postgres(db)
  let id = fresh("r")
  assert store.save(id, answer("hi")) == Ok(Nil)
  let refused = storage.Defect(detail: "P0001 raise_exception")
  assert refused_change(db, fn(tx) { sql.change_answer(tx, id) }) == refused
  assert refused_change(db, fn(tx) { sql.truncate_answers(tx) }) == refused
  assert store.find(id) == Ok(Some(answer("hi")))
  // Only erasure takes an answer away (ADR-0103).
  assert model_erasure.erase(db, [id]) == Ok(Nil)
  assert store.find(id) == Ok(None)
}

pub fn equal_and_different_saves_at_once_keep_one_answer_test() -> Nil {
  use db <- with_db
  let store = models.postgres(db)
  let same = fresh("r")
  let equal_results =
    at_once(
      list.repeat(Nil, 20)
      |> list.map(fn(_) { fn() { store.save(same, answer("hi")) } }),
    )
  assert list.count(equal_results, fn(result) { result == Ok(Nil) }) == 1
  assert store.find(same) == Ok(Some(answer("hi")))
  let jobs =
    int.range(from: 1, to: 21, with: [], run: list.prepend)
    |> list.reverse
    |> list.map(fn(number) {
      fn() {
        let id = fresh("r") <> "-" <> int.to_string(number)
        #(id, store.save(id, answer("hi")))
      }
    })
  let different = at_once(jobs)
  assert list.all(different, fn(pair) { pair.1 == Ok(Nil) })
  list.each(different, fn(pair) {
    assert store.find(pair.0) == Ok(Some(answer("hi")))
  })
}
