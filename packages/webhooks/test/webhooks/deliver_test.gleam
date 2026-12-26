//// The slice with a fake store and a fake program. No database, no network.

import gleam/erlang/process
import gleam/list
import gleam/option.{None}
import webhooks/deliver/handler
import webhooks/domain
import webhooks/ports.{type Message, type Store, Message, Store}

const message =
  Message(
    notice: domain.Notice(
      key_id: "k1",
      number: 7,
      about: domain.Turn(
        turn_id: "t1",
        conversation: "orders",
        team: None,
        state: domain.Done,
      ),
      created_at: "2027-01-01T00:00:00Z",
    ),
    url: "https://hooks.example.com/in",
    salt: "salt",
    sent_at: 1_798_761_600,
  )

/// What the store and the program were asked to do, in order.
fn asked(
  store: Store,
  answer: Result(Nil, ports.SendError),
) -> #(handler.Step, List(String)) {
  let calls = process.new_subject()
  let watched =
    Store(
      find: store.find,
      delivered: fn() {
        process.send(calls, "delivered")
        store.delivered()
      },
      failed: fn(failed) {
        assert failed == message
        process.send(calls, "failed")
        store.failed(failed)
      },
    )
  let step =
    handler.handle(watched, fn(sent: Message) {
      assert sent == message
      process.send(calls, "sent")
      answer
    })
  #(step, all(calls))
}

fn all(calls: process.Subject(String)) -> List(String) {
  case process.receive(calls, within: 0) {
    Ok(call) -> [call, ..all(calls)]
    Error(Nil) -> []
  }
}

fn store(found: Result(ports.Standing, ports.StoreError)) -> Store {
  Store(find: fn() { found }, delivered: fn() { Ok(Nil) }, failed: fn(_) {
    Ok(Nil)
  })
}

pub fn a_message_that_was_taken_is_finished_test() -> Nil {
  assert asked(store(Ok(ports.Due(message))), Ok(Nil))
    == #(handler.Finished, ["sent", "delivered"])
}

pub fn a_message_that_was_not_taken_goes_again_test() -> Nil {
  assert asked(store(Ok(ports.Due(message))), Error(ports.OtherStatus(500)))
    == #(handler.Later("HTTP 500"), ["sent", "failed"])
}

/// The program may get it twice, but never not at all.
pub fn a_record_that_is_lost_sends_the_message_again_test() -> Nil {
  let due = store(Ok(ports.Due(message)))
  assert asked(
      Store(..due, delivered: fn() { Error(ports.NotStored("away")) }),
      Ok(Nil),
    )
    == #(handler.Later("away"), ["sent", "delivered"])
  assert asked(
      Store(..due, failed: fn(_) { Error(ports.NotStored("away")) }),
      Error(ports.OtherStatus(500)),
    )
    == #(handler.Later("HTTP 500; away"), ["sent", "failed"])
}

pub fn nothing_else_is_sent_test() -> Nil {
  assert asked(store(Ok(ports.Delivered)), Ok(Nil)) == #(handler.Finished, [])
  assert asked(store(Ok(ports.Missed)), Ok(Nil))
    == #(handler.GaveUp("a day has passed"), [])
  assert asked(store(Ok(ports.Held)), Ok(Nil))
    == #(handler.Later("the address is off or has just failed"), [])
  assert asked(store(Error(ports.NotStored("away"))), Ok(Nil))
    == #(handler.Later("away"), [])
}

/// The operator reads these with the job.
pub fn each_reason_is_kept_in_words_test() -> Nil {
  let due = store(Ok(ports.Due(message)))
  list.each(
    [
      #(ports.HostNotListed, "the host is not listed any more"),
      #(ports.OtherStatus(404), "HTTP 404"),
      #(ports.NoAnswer, "no answer in time"),
      #(ports.CertificateRefused, "the certificate was refused"),
      #(ports.NoConnection, "no connection"),
      #(ports.ConnectionBroke, "the connection broke"),
    ],
    fn(one) {
      assert asked(due, Error(one.0))
        == #(handler.Later(one.1), ["sent", "failed"])
    },
  )
  assert asked(store(Error(ports.NoSuchNotice)), Ok(Nil))
    == #(handler.Later("no such notice"), [])
  assert asked(store(Error(ports.UnreadableNotice)), Ok(Nil))
    == #(handler.Later("a notice that cannot be read"), [])
}
