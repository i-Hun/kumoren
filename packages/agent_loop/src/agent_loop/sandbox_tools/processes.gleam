//// The bash text of background processes. A process is a session of its own in
//// the sandbox with a directory under `.kumonren/jobs`, so it outlives the
//// command that started it, on every driver, until the sandbox stops.

import gleam/int
import gleam/result
import gleam/string

/// Most processes that may run at once.
pub const running_limit = 8

/// Output is kept in two files of this size: the latest one to two of them.
pub const segment_bytes = 500_000

/// Most new output that one reading shows.
pub const reading_bytes = 40_000

/// Exit codes of the scripts below.
pub const too_many = 90

pub const no_process = 91

/// A restart of the sandbox gives its first process a new start time.
///
/// The sandbox refuses a signal to a process group, so `members` finds the live
/// processes of a session in /proc. The supervisor leads the session, and a
/// program that makes a process group of its own, as `timeout` does, stays in it.
/// The name of a program in `stat` may hold
/// spaces, brackets and new lines, so the fields are read after the last `) `.
const library =
  "root=.kumonren/jobs
boot() { printf '%s %s' \"$(cat /proc/sys/kernel/random/boot_id)\" \"$(sed 's/.*) //' /proc/1/stat | cut -d ' ' -f 20)\"; }
members() {
  local file line state parent group session rest
  live=()
  for file in /proc/[0-9]*/stat; do
    line=
    IFS= read -r -d '' line 2>/dev/null <\"$file\"
    read -r state parent group session rest <<<\"${line##*') '}\"
    [ \"$session\" = \"$1\" ] && [ \"$state\" != Z ] || continue
    file=\"${file%/stat}\"
    live+=(\"${file#/proc/}\")
  done
  [ \"${#live[@]}\" -gt 0 ]
}
running() {
  [ \"$(cat \"$1/boot\" 2>/dev/null)\" = \"$(boot)\" ] &&
    members \"$(cat \"$1/pid\" 2>/dev/null)\"
}
status() {
  if running \"$1\"; then echo running
  elif [ -f \"$1/stopped\" ]; then echo stopped
  elif [ -f \"$1/exit\" ]; then echo \"ended with exit code $(cat \"$1/exit\")\"
  elif [ \"$(cat \"$1/boot\")\" != \"$(boot)\" ]; then echo 'lost: the sandbox restarted'
  elif [ -f \"$1/exit_after_term\" ]; then echo \"ended with exit code $(cat \"$1/exit_after_term\")\"
  else echo killed
  fi
}
jobs_in_order() { ls \"$root\" 2>/dev/null | sort -n; }
"

/// Tells once which processes ended because the sandbox restarted. It goes in
/// front of a command of the model, in a subshell of its own.
const notice = library <> "for id in $(jobs_in_order); do
  job=\"$root/$id\"
  [ -f \"$job/exit\" ] || [ -f \"$job/stopped\" ] || [ -f \"$job/told\" ] && continue
  [ \"$(cat \"$job/boot\")\" = \"$(boot)\" ] && continue
  printf '[the sandbox restarted: process %s was lost: %s]\\n' \"$id\" \"$(head -c 200 \"$job/command\")\"
  : > \"$job/told\"
done
"

/// Runs the command and keeps the latest of its output. It goes on reading
/// whatever the command prints, so the limit never stops the process.
///
/// A stop of the sandbox sends TERM to the supervisor too. It then writes the
/// code to `exit_after_term`, not `exit`, so that after the restart the process
/// reads as lost.
const supervisor =
  "dir=\"$1\" segment=\"$2\" base=0
echo $$ > \"$dir/pid\"
result=exit
trap 'result=exit_after_term' TERM
bash -c \"$(cat \"$dir/command\")\" </dev/null 2>&1 | {
  trap '' TERM
  while :; do
    stdbuf -o0 head -c \"$segment\" >> \"$dir/out\"
    [ \"$(stat -c %s \"$dir/out\")\" -ge \"$segment\" ] || break
    base=$((base + segment))
    {
      flock 9
      mv \"$dir/out\" \"$dir/prev\"
      : > \"$dir/out\"
      echo \"$base\" > \"$dir/base\"
    } 9>\"$dir/lock\"
  done
}
code=\"${PIPESTATUS[0]}\"
echo \"$code\" > \"$dir/$result\""

/// Arguments: the command, the running limit, the size of a segment and the
/// supervisor. Prints the number of the new process.
const begin =
  "mkdir -p \"$root\" || exit 1
count=0
for id in $(jobs_in_order); do
  running \"$root/$id\" && count=$((count + 1))
done
[ \"$count\" -lt \"$2\" ] || exit 90
for id in $(jobs_in_order | head -n -20); do
  running \"$root/$id\" || rm -rf -- \"$root/$id\"
done
last=\"$(jobs_in_order | tail -n 1)\"
id=$((${last:-0} + 1))
dir=\"$root/$id\"
mkdir \"$dir\" || exit 1
printf %s \"$1\" > \"$dir/command\" && boot > \"$dir/boot\" && : > \"$dir/out\" || exit 1
setsid bash -c \"$4\" job \"$dir\" \"$3\" </dev/null >/dev/null 2>&1 &
for _ in {1..200}; do
  [ -s \"$dir/pid\" ] && break
  sleep 0.01
done
[ -s \"$dir/pid\" ] || exit 1
echo \"$id\""

/// Shows what `$dir` printed since the last reading and its state. `$2` is the
/// most bytes to show.
const show =
  "exec 9>\"$dir/lock\"
flock 9
seen=\"$(cat \"$dir/seen\" 2>/dev/null || echo 0)\"
state=\"$(status \"$dir\")\"
base=\"$(cat \"$dir/base\" 2>/dev/null || echo 0)\"
total=$((base + $(stat -c %s \"$dir/out\")))
oldest=\"$base\"
[ -f \"$dir/prev\" ] && oldest=$((base - $(stat -c %s \"$dir/prev\")))
from=\"$seen\"
[ \"$from\" -ge \"$oldest\" ] || from=\"$oldest\"
[ $((total - from)) -le \"$2\" ] || from=$((total - $2))
[ \"$from\" -le \"$seen\" ] || echo \"[$((from - seen)) bytes of earlier output are not shown; the latest are in $dir/prev and $dir/out]\"
if [ \"$from\" -lt \"$base\" ]; then
  tail -c \"$((base - from))\" \"$dir/prev\"
  head -c \"$((total - base))\" \"$dir/out\"
else
  tail -c \"+$((from - base + 1))\" \"$dir/out\" | head -c \"$((total - from))\"
fi
echo \"$total\" > \"$dir/seen\"
[ \"$total\" -gt \"$seen\" ] || echo '[no new output]'
printf '\\n[process %s: %s]\\n' \"$1\" \"$state\""

const find =
  "dir=\"$root/$1\"
[ -d \"$dir\" ] || exit 91
"

/// Arguments: the number and a literal line to look for. Unlike `show`, this
/// leaves the next reading of the process tool alone.
pub const look = library <> find <> "exec 9>\"$dir/lock\" || exit 1
flock 9 || exit 1
state=\"$(status \"$dir\")\"
files=(\"$dir/out\")
[ ! -f \"$dir/prev\" ] || files=(\"$dir/prev\" \"$dir/out\")
marker=-
if [ -n \"$2\" ]; then
  cat \"${files[@]}\" | LC_ALL=C grep -aF -- \"$2\" >/dev/null
  case \"${PIPESTATUS[*]}\" in
    '0 0') marker=matched ;;
    '0 1') ;;
    *) exit 1 ;;
  esac
fi
printf '%s\\n%s\\n' \"$marker\" \"$state\"
set -o pipefail
cat \"${files[@]}\" | tail -c 4000"

pub type LookError {
  InvalidLook
}

pub fn parse_look(
  output: String,
) -> Result(#(Bool, String, String), LookError) {
  let split = fn(text) {
    string.split_once(text, "\n") |> result.replace_error(InvalidLook)
  }
  use #(marker, rest) <- result.try(split(output))
  use #(state, text) <- result.try(split(rest))
  case marker, valid_state(state) {
    "matched", True -> Ok(#(True, state, text))
    "-", True -> Ok(#(False, state, text))
    _, _ -> Error(InvalidLook)
  }
}

/// A command can write to its own exit file. Accept only what `status` would
/// print for a real shell exit code.
fn valid_state(state: String) -> Bool {
  case state {
    "running" | "stopped" | "killed" | "lost: the sandbox restarted" -> True
    "ended with exit code " <> code ->
      case int.parse(code) {
        Ok(n) if n >= 0 && n <= 255 -> int.to_string(n) == code
        _ -> False
      }
    _ -> False
  }
}

/// Arguments: the number, the bytes to show and the seconds to wait.
const await =
  "SECONDS=0
while running \"$dir\" && [ \"$SECONDS\" -lt \"$3\" ]; do sleep 0.2; done
"

const end =
  "if running \"$dir\"; then
  : > \"$dir/stopped\"
  for pid in \"${live[@]}\"; do kill -TERM \"$pid\" 2>/dev/null; done
  SECONDS=0
  while [ \"$SECONDS\" -lt 4 ]; do
    running \"$dir\" || break
    sleep 0.1
  done
  SECONDS=0
  while [ \"$SECONDS\" -lt 4 ]; do
    running \"$dir\" || break
    for pid in \"${live[@]}\"; do kill -KILL \"$pid\" 2>/dev/null; done
    sleep 0.1
  done
fi
"

const table =
  "for id in $(jobs_in_order); do
  job=\"$root/$id\"
  printf '%s | %s | %s\\n' \"$id\" \"$(status \"$job\")\" \"$(head -c 200 \"$job/command\" | tr '\\n' ' ')\"
done"

pub type Script {
  Begin
  List
  Read
  Wait
  Stop
}

/// The script and, for `Begin`, what it takes after the command and the limits.
pub fn script(script: Script) -> String {
  case script {
    Begin -> library <> begin
    List -> library <> table
    Read -> library <> find <> show
    Wait -> library <> find <> await <> show
    Stop -> library <> find <> end <> show
  }
}

pub fn supervisor_script() -> String {
  supervisor
}

/// One line in front of a command of the model, so the command keeps its own
/// text. It costs nothing before the first background process.
pub fn restart_notice() -> String {
  let quoted =
    notice
    |> string.replace("\\", "\\\\")
    |> string.replace("'", "\\'")
    |> string.replace("\n", "\\n")
  notice_guard <> "(eval $'" <> quoted <> "')\n"
}

/// How the line of `restart_notice` begins.
pub const notice_guard = "[ ! -d .kumonren/jobs ] || "
