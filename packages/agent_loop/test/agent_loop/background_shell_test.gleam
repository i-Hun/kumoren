//// Background processes on a real shell, through the script of the sandbox
//// image. Needs bash, coreutils, util-linux and procfs, as the image has them.

import agent_loop
import agent_loop/ports.{ToolCall}
import agent_loop/real_shell
import agent_loop/sandbox_tools/handler
import agent_loop/sandbox_tools/ports as sandbox
import agent_loop/sandbox_tools/processes
import agent_loop/tools.{type ToolReport, Errored, Returned}
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/string

fn use_tool(
  directory: String,
  name: String,
  arguments: List(#(String, Json)),
) -> ToolReport {
  handler.run(
    sandbox.Sandbox(run: fn(command, seconds) {
      Ok(real_shell.shell(directory, command, seconds))
    }),
    ToolCall("c", name, json.to_string(json.object(arguments))),
  )
}

fn start(directory: String, command: String) -> ToolReport {
  use_tool(directory, "bash", [
    #("command", json.string(command)),
    #("background", json.bool(True)),
  ])
}

fn follow(directory: String, action: String, id: Int) -> String {
  let report =
    use_tool(directory, "process", [
      #("action", json.string(action)),
      #("id", json.int(id)),
    ])
  case report {
    Returned(_, content) -> string.trim_end(content)
    Errored(_, content) -> "error: " <> content
    tools.Showed(..) | tools.Aborted(..) | tools.NeedsHuman(..) ->
      "another report"
  }
}

fn look(
  directory: String,
  line: String,
) -> Result(#(Bool, String, String), agent_loop.LookError) {
  let output = real_shell.shell(directory, agent_loop.look_command(1, line), 5)
  assert output.exit_code == 0
  agent_loop.parse_look(output.text)
}

pub fn looking_at_an_ended_process_does_not_rewind_read_test() -> Nil {
  use directory <- real_shell.in_directory
  let assert Returned(_, _) =
    start(directory, "echo first; echo second; exit 3")
  assert follow(directory, "wait", 1)
    == "first\nsecond\n\n[process 1: ended with exit code 3]"
  assert look(directory, "")
    == Ok(#(False, "ended with exit code 3", "first\nsecond\n"))
  assert follow(directory, "read", 1)
    == "[no new output]\n\n[process 1: ended with exit code 3]"
}

pub fn looking_for_a_missing_process_has_its_own_exit_code_test() -> Nil {
  use directory <- real_shell.in_directory
  let output = real_shell.shell(directory, agent_loop.look_command(1, ""), 5)
  assert output.exit_code == agent_loop.no_process
}

pub fn looking_for_literal_text_in_running_output_test() -> Nil {
  use directory <- real_shell.in_directory
  let line = "-it's \"$HOME\".*"
  let assert Returned(_, _) =
    start(directory, "echo \"prefix -it's \\\"\\$HOME\\\".* suffix\"; sleep 60")
  let _ =
    real_shell.shell(
      directory,
      "until [ -s .kumonren/jobs/1/out ]; do sleep 0.05; done",
      5,
    )
  let text = "prefix " <> line <> " suffix\n"
  let absent = look(directory, "prefix .* suffix")
  let present = look(directory, line)
  let stopped = follow(directory, "stop", 1)
  assert absent == Ok(#(False, "running", text))
  assert present == Ok(#(True, "running", text))
  assert string.starts_with(stopped, text)
  let assert Ok(#(True, "stopped", _)) = look(directory, line)
}

pub fn looking_across_segments_searches_more_than_the_tail_test() -> Nil {
  use directory <- real_shell.in_directory
  let assert Returned(_, _) =
    start(directory, "printf 'start%499993sready' ''; printf '%3995s' ''")
  let _ = follow(directory, "wait", 1)
  let assert Ok(#(True, "ended with exit code 0", tail)) =
    look(directory, "ready")
  assert tail == "ready" <> string.repeat(" ", 3995)
  let assert Ok(#(True, _, _)) = look(directory, "start")
}

pub fn looking_rejects_untrusted_headers_test() -> Nil {
  let invalid = Error(processes.InvalidLook)
  assert agent_loop.parse_look("matched\nended with exit code 0 and more\n")
    == invalid
  assert agent_loop.parse_look("-\nended with exit code -1\n") == invalid
  assert agent_loop.parse_look("-\nrunning extra\n") == invalid
  assert agent_loop.parse_look("bad\nrunning\n") == invalid
  assert agent_loop.parse_look("-\nrunning") == invalid
  assert agent_loop.parse_look("-\nkilled\n") == Ok(#(False, "killed", ""))
}

pub fn a_process_outlives_its_call_and_gives_only_new_output_test() -> Nil {
  use directory <- real_shell.in_directory
  let assert Returned(_, started) =
    start(
      directory,
      "echo first; while [ ! -e go ]; do sleep 0.05; done; echo second; exit 3",
    )
  assert string.starts_with(started, "started process 1:")
  let _ = real_shell.shell(directory, "sleep 0.3", 5)
  assert follow(directory, "read", 1) == "first\n\n[process 1: running]"
  assert follow(directory, "read", 1)
    == "[no new output]\n\n[process 1: running]"
  let _ = real_shell.shell(directory, "touch go", 5)
  assert follow(directory, "wait", 1)
    == "second\n\n[process 1: ended with exit code 3]"
}

pub fn stop_ends_a_process_and_its_children_test() -> Nil {
  use directory <- real_shell.in_directory
  let assert Returned(_, _) =
    start(directory, "sleep 60 & echo $! > child; wait")
  let _ = real_shell.shell(directory, "sleep 0.3", 5)
  assert string.contains(follow(directory, "stop", 1), "[process 1: stopped]")
  assert real_shell.shell(directory, "kill -0 $(cat child) 2>/dev/null", 5).exit_code
    == 1
  assert follow(directory, "read", 9) == "error: there is no process 9"
}

pub fn only_so_many_processes_run_at_once_test() -> Nil {
  use directory <- real_shell.in_directory
  let ids = int.range(1, processes.running_limit + 1, [], list.prepend)
  list.each(ids, fn(_) {
    let assert Returned(_, _) = start(directory, "sleep 60")
  })
  assert start(directory, "sleep 60")
    == Errored("c", "already 8 processes run: stop one first")
  let _ = follow(directory, "stop", 1)
  let assert Returned(_, _) = start(directory, "sleep 60")
  list.each([9, ..ids], follow(directory, "stop", _))
}

pub fn only_the_latest_output_is_kept_and_shown_test() -> Nil {
  use directory <- real_shell.in_directory
  let assert Returned(_, _) =
    start(directory, "head -c 1700000 /dev/zero | tr '\\0' x; echo END")
  let shown = follow(directory, "wait", 1)
  assert string.starts_with(shown, "[")
  assert string.contains(shown, "bytes of earlier output are not shown")
  assert string.contains(shown, "xEND\n")
  assert string.length(shown) < processes.reading_bytes + 1000
  let kept =
    real_shell.shell(directory, "cat .kumonren/jobs/1/{prev,out} | wc -c", 5)
  let assert Ok(bytes) = int.parse(string.trim(kept.text))
  assert bytes <= 2 * processes.segment_bytes
}

pub fn reading_during_a_rotation_gives_no_shell_errors_test() -> Nil {
  use directory <- real_shell.in_directory
  let assert Returned(_, _) = start(directory, "exec yes")
  list.each(int.range(0, 100, [], list.prepend), fn(_) {
    let shown = follow(directory, "read", 1)
    assert !string.contains(shown, "stat:")
    assert !string.contains(shown, "integer")
    assert !string.contains(shown, "arithmetic")
    assert string.contains(shown, "[process 1: running]")
  })
  let _ = follow(directory, "stop", 1)
}

pub fn a_stopped_process_may_finish_and_print_test() -> Nil {
  use directory <- real_shell.in_directory
  let assert Returned(_, _) =
    start(
      directory,
      "trap 'echo bye; sleep 0.3; echo > cleaned; exit 0' TERM; : > ready; while :; do sleep 0.1; done",
    )
  let _ =
    real_shell.shell(directory, "until [ -e ready ]; do sleep 0.05; done", 5)
  assert string.contains(follow(directory, "stop", 1), "bye")
  assert real_shell.shell(directory, "test -e cleaned", 5).exit_code == 0
}

/// Another start time of the first process is what a restart looks like.
pub fn a_restart_is_told_once_test() -> Nil {
  use directory <- real_shell.in_directory
  let assert Returned(_, _) = start(directory, "sleep 1")
  let _ = real_shell.shell(directory, "echo old > .kumonren/jobs/1/boot", 5)
  let assert Returned(_, first) =
    use_tool(directory, "bash", [#("command", json.string("echo hi"))])
  assert string.contains(
    first,
    "[the sandbox restarted: process 1 was lost: sleep 1]",
  )
  assert string.contains(first, "hi")
  let assert Returned(_, second) =
    use_tool(directory, "bash", [#("command", json.string("echo hi"))])
  assert second == "hi\n[exit code 0]"
  assert string.contains(
    follow(directory, "read", 1),
    "lost: the sandbox restarted",
  )
}

/// The policy of the real sandbox refuses a signal to a process group. This
/// `kill` refuses a negative target in every bash that the command starts.
const no_group_signals =
  "kill() {
  local target
  for target; do
    case $target in -[1-9]*) return 1 ;; esac
  done
  builtin kill \"$@\"
}
export -f kill
"

fn use_refusing_group_signals(
  directory: String,
  name: String,
  arguments: List(#(String, Json)),
) -> ToolReport {
  handler.run(
    sandbox.Sandbox(run: fn(command, seconds) {
      Ok(real_shell.shell(directory, no_group_signals <> command, seconds))
    }),
    ToolCall("c", name, json.to_string(json.object(arguments))),
  )
}

pub fn without_group_signals_a_process_is_followed_and_stopped_test() -> Nil {
  use directory <- real_shell.in_directory
  let process = fn(action) {
    let assert Returned(_, content) =
      use_refusing_group_signals(directory, "process", [
        #("action", json.string(action)),
        #("id", json.int(1)),
      ])
    content
  }
  // The child of the trap is born after TERM was sent.
  let assert Returned(_, _) =
    use_refusing_group_signals(directory, "bash", [
      #(
        "command",
        json.string(
          "trap 'sleep 60 & echo $! > late; wait' TERM; sleep 60 & echo $! > child; wait",
        ),
      ),
      #("background", json.bool(True)),
    ])
  let _ =
    real_shell.shell(directory, "until [ -s child ]; do sleep 0.05; done", 5)
  assert string.contains(process("read"), "[process 1: running]")
  assert string.contains(process("stop"), "[process 1: stopped]")
  assert real_shell.shell(
      directory,
      "[ -s child ] && [ -s late ] && ! kill -0 $(cat child) 2>/dev/null && ! kill -0 $(cat late) 2>/dev/null",
      5,
    ).exit_code
    == 0
}

/// A stop of the sandbox sends TERM to every process before it restarts.
pub fn a_process_ended_by_a_sandbox_stop_is_told_as_lost_test() -> Nil {
  use directory <- real_shell.in_directory
  let assert Returned(_, _) = start(directory, "sleep 60")
  let _ =
    real_shell.shell(
      directory,
      "group=-$(cat .kumonren/jobs/1/pid); kill -TERM -- $group; while kill -0 -- $group 2>/dev/null; do sleep 0.05; done",
      5,
    )
  // Without a restart it says how the command ended.
  assert string.contains(
    follow(directory, "read", 1),
    "[process 1: ended with exit code 143]",
  )
  let _ = real_shell.shell(directory, "echo old > .kumonren/jobs/1/boot", 5)
  let assert Ok(#(False, "lost: the sandbox restarted", _)) =
    look(directory, "")
  let assert Returned(_, told) =
    use_tool(directory, "bash", [#("command", json.string("echo hi"))])
  assert string.contains(
    told,
    "[the sandbox restarted: process 1 was lost: sleep 60]",
  )
  assert string.contains(
    follow(directory, "read", 1),
    "[process 1: lost: the sandbox restarted]",
  )
}

/// `timeout` moves itself and its child to a process group of their own.
pub fn stop_ends_children_in_another_process_group_test() -> Nil {
  use directory <- real_shell.in_directory
  let assert Returned(_, _) =
    start(directory, "timeout 100 bash -c 'echo $$ > child; exec sleep 97'")
  let _ =
    real_shell.shell(directory, "until [ -s child ]; do sleep 0.05; done", 5)
  assert string.contains(follow(directory, "stop", 1), "[process 1: stopped]")
  assert real_shell.shell(directory, "kill -0 $(cat child) 2>/dev/null", 5).exit_code
    == 1
}
