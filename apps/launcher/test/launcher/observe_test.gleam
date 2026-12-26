import gleam/http
import gleam/otp/static_supervisor as supervisor
import gleam/string
import launcher/observe
import launcher/operation
import launcher/router.{type Context, Context}
import metrics
import sandbox.{type Refusal}
import wisp/simulate

fn context(refusal: Refusal) -> Context {
  let answer = fn(_) { Error(refusal) }
  Context(
    start: fn(_, _) { Error(refusal) },
    stop: answer,
    remove: answer,
    state: fn(_) { Error(refusal) },
    run: fn(_, _, _, _) { Error(refusal) },
    look: fn(_, _, _) { Error(refusal) },
    ready: fn() { Error(refusal) },
    token: "token",
    hub_url: "http://hub",
  )
}

pub fn a_failed_probe_is_not_counted_test() -> Nil {
  let tally = metrics.tally()
  let assert Ok(_) =
    supervisor.new(supervisor.OneForOne)
    |> supervisor.add(metrics.supervised(tally))
    |> supervisor.start
  let broken = observe.counted(context(sandbox.Unavailable("down")), tally)
  let response = router.handle(simulate.request(http.Get, "/readyz"), broken)
  assert response.status == 503
  let text = metrics.render(observe.families(Ok(0), metrics.read(tally)))
  assert string.contains(text, "{operation=\"state\"} 0\n")
}

pub fn only_faults_of_the_installation_are_counted_test() -> Nil {
  let tally = metrics.tally()
  let assert Ok(_) =
    supervisor.new(supervisor.OneForOne)
    |> supervisor.add(metrics.supervised(tally))
    |> supervisor.start
  let broken =
    observe.counted(context(sandbox.Unavailable("secret-name")), tally)
  let assert Error(_) = broken.start("secret-name", operation.anything())
  let assert Error(_) = broken.start("secret-name", operation.anything())
  let assert Error(_) = broken.run("secret-name", "ls", 1, operation.anything())
  let assert Error(_) = broken.look("secret-name", "ls", 1)
  let refused = observe.counted(context(sandbox.InvalidName), tally)
  let assert Error(_) = refused.stop("?")
  let assert Error(_) = refused.look("?", "ls", 1)
  let text = metrics.render(observe.families(Ok(2), metrics.read(tally)))
  assert string.contains(text, "kumonren_sandbox_backend_up 1\n")
  assert string.contains(text, "kumonren_sandboxes_awake 2\n")
  assert string.contains(text, "{operation=\"start\"} 2\n")
  assert string.contains(text, "{operation=\"command\"} 2\n")
  assert string.contains(text, "{operation=\"stop\"} 0\n")
  assert !string.contains(text, "secret-name")
  let failed = Error(sandbox.Unavailable("x"))
  let down = metrics.render(observe.families(failed, metrics.read(tally)))
  assert string.contains(down, "kumonren_sandbox_backend_up 0\n")
  assert !string.contains(down, "kumonren_sandboxes_awake")
}
