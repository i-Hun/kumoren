//// What the launcher tells the operator about the sandboxes. No name of a
//// sandbox leaves it: a name belongs to a person.

import gleam/dict.{type Dict}
import gleam/list
import gleam/result
import launcher/router.{type Context, Context}
import metrics.{type Family, type Tally, Counter, Family, Gauge, Sample}
import sandbox.{type Refusal}

const operations = ["start", "stop", "remove", "state", "command"]

/// The same use cases, with every failure of what runs the sandboxes counted.
pub fn counted(context: Context, tally: Tally) -> Context {
  let note = fn(operation) {
    fn(refusal) {
      case fault(refusal) {
        True -> metrics.add(tally, operation, 1)
        False -> Nil
      }
      refusal
    }
  }
  Context(
    ..context,
    start: fn(name, allowed) {
      context.start(name, allowed) |> result.map_error(note("start"))
    },
    stop: fn(name) { result.map_error(context.stop(name), note("stop")) },
    remove: fn(name) { result.map_error(context.remove(name), note("remove")) },
    state: fn(name) { result.map_error(context.state(name), note("state")) },
    run: fn(name, command, seconds, allowed) {
      context.run(name, command, seconds, allowed)
      |> result.map_error(note("command"))
    },
    look: fn(name, command, seconds) {
      context.look(name, command, seconds) |> result.map_error(note("command"))
    },
  )
}

/// Whether the refusal is a fault of the installation and not of the caller.
fn fault(refusal: Refusal) -> Bool {
  case refusal {
    sandbox.Unavailable(_) | sandbox.Failed(_) -> True
    sandbox.InvalidName
    | sandbox.InvalidCommand
    | sandbox.NotRunning
    | sandbox.NotReady
    | sandbox.UnknownImage
    | sandbox.UnknownSize
    | sandbox.OtherImage
    | sandbox.OtherSize -> False
  }
}

/// `awake` is the number of sandboxes that are not stopped, if it is known.
pub fn families(
  awake: Result(Int, Refusal),
  counted: Dict(String, Int),
) -> List(Family) {
  let sandboxes = case awake {
    Ok(number) -> [
      up(1),
      metrics.single(
        "kumonren_sandboxes_awake",
        "Sandboxes that are not stopped.",
        Gauge,
        number,
      ),
    ]
    Error(_) -> [up(0)]
  }
  let errors =
    Family(
      "kumonren_sandbox_errors_total",
      "Operations on sandboxes that failed.",
      Counter,
      {
        use operation <- list.map(operations)
        Sample([#("operation", operation)], metrics.value(counted, operation))
      },
    )
  list.append(sandboxes, [errors])
}

fn up(value: Int) -> Family {
  metrics.single(
    "kumonren_sandbox_backend_up",
    "Whether what runs the sandboxes answers.",
    Gauge,
    value,
  )
}
