import envoy
import gleam/erlang/process
import gleam/int
import gleam/option.{None, Some}
import pog
import storage
import wiki
import wiki_collection as collection

pub fn claiming_excludes_other_hubs_and_a_paused_commit_test() -> Nil {
  let assert Ok(url) = envoy.get("DATABASE_URL")
  let assert Ok(pool) = storage.pool(process.new_name("wiki_claim"), url, 2)
  let assert Ok(started) = pog.start(pool)
  let db = started.data
  let person = "collector-" <> int.to_string(int.random(1_000_000_000))
  let scope = "personal/" <> person
  let assert Ok(Nil) = wiki.switch(db, scope, True)
  let assert Ok(Nil) = wiki.switch(db, "installation", True)
  let assert Ok(Nil) =
    collection.message(db, person, person, "launch", 1, "Launch on Friday.")
  let assert Ok(Some(job)) = collection.claim(db)
  assert job.person == person && job.text == "Launch on Friday."
  assert collection.claim(db) == Ok(None)
  let assert Ok(Nil) = collection.pause(db, person, True)
  assert collection.active(db, job) == Ok(False)
  assert collection.finish(db, job, 32, fn(_) { Ok(1) }) == Ok(0)
  assert collection.claim(db) == Ok(None)
  let assert Ok(Nil) = collection.pause(db, person, False)
  let assert Ok(Some(again)) = collection.claim(db)
  assert again.key == job.key && again.lease != job.lease
  assert collection.finish(db, job, 32, fn(_) { Ok(1) }) == Ok(0)
  assert collection.finish(db, again, 32, fn(_) { Ok(1) }) == Ok(1)
  assert collection.claim(db) == Ok(None)
  let assert Ok(state) = collection.status(db, person)
  assert state.changes == 1 && state.tokens == 32
  let assert Ok(Nil) = wiki.switch(db, scope, False)
  let assert Ok(Nil) = wiki.switch(db, "installation", False)
  process.send_exit(started.pid)
}
