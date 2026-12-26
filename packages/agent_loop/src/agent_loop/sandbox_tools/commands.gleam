//// Ported from oh-my-pi (MIT, © Mario Zechner, Can Bölük,
//// Stencil Labs, Inc.):
//// packages/coding-agent/src/tools/read.ts, commit 268d05b.
//// packages/coding-agent/src/tools/grep.ts, commit 268d05b.
//// packages/coding-agent/src/tools/write.ts, commit 268d05b.
//// packages/coding-agent/src/tools/bash.ts, commit 268d05b.
////
//// The bash text of each tool. Every script is a constant: what the model wrote
//// comes in as quoted positional arguments and is never a part of a script.

import agent_loop/sandbox_tools/domain.{type Request}
import agent_loop/sandbox_tools/processes
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string

/// Exit codes of the scripts below.
pub const no_file = 80

/// The file is not UTF-8 text or holds a null character.
pub const not_text = 81

/// The text to replace is not in the file.
pub const not_found = 82

/// The text to replace occurs more than once.
pub const not_unique = 83

/// Time limit of every tool but bash.
pub const file_seconds = 60

/// Refuses what is not a regular file, such as a pipe that nobody writes to,
/// and what a report cannot show without a loss. A few bytes over the limit
/// show that there is more, also when the last character is cut.
const read =
  "[ -f \"$1\" ] || exit 80
tr -d '\\000' < \"$1\" | iconv -f utf-8 -t utf-8 2>/dev/null | cmp -s -- - \"$1\" || exit 81
tail -n \"+$2\" < \"$1\" | head -n \"$3\" | head -c \"$4\""

/// The exit code is the one of grep: 1 means no match, 2 an error.
const search =
  "limit=\"$1\"; shift
LC_ALL=C.UTF-8 grep --recursive --perl-regexp --line-number --with-filename \\
  --color=never --binary-files=without-match --devices=skip --exclude-dir=.git \\
  \"$@\" | cut -b 1-1000 | head -n \"$limit\"
exit \"${PIPESTATUS[0]}\""

const write =
  "case \"$1\" in */*)
  directory=\"${1%/*}\"
  [ -z \"$directory\" ] || mkdir -p -- \"$directory\" || exit 1
esac
printf %s \"$2\" > \"$1\""

/// Works on bytes, so the rest of the file stays as it is. Perl, which every
/// Debian has, prints where the text occurs first and last: the same place if it
/// is unique, -1 if it is not there. Writing into the old file keeps its mode
/// and links.
const edit =
  "[ -f \"$1\" ] || exit 80
places=\"$(perl -0777 -ne 'BEGIN { $old = shift } print index($_, $old), q( ), rindex($_, $old)' \\
  -- \"$2\" < \"$1\")\" || exit 1
at=\"${places% *}\"
[ \"$at\" != -1 ] || exit 82
[ \"$at\" = \"${places#* }\" ] || exit 83
new=\"$(mktemp)\" || exit 1
trap 'rm -f \"$new\"' EXIT
{ head -c \"$at\" < \"$1\" && printf %s \"$3\" && tail -c \"+$((at + $4 + 1))\" < \"$1\"; } > \"$new\" \\
  && cat \"$new\" > \"$1\" || exit 1
head -c \"$at\" < \"$1\" | wc -l"

/// The command and the seconds it may take.
pub fn command(request: Request, bytes bytes: Int) -> #(String, Int) {
  case request {
    domain.Read(path:, offset:, limit:) -> #(
      with_arguments(read, [
        file(path),
        int.to_string(offset),
        int.to_string(limit + 1),
        int.to_string(bytes + 4),
      ]),
      file_seconds,
    )
    domain.Search(pattern:, path:, glob:, letter_case:, limit:) -> {
      let glob = case glob {
        Some(glob) -> ["--include=" <> glob]
        None -> []
      }
      let letter_case = case letter_case {
        domain.IgnoreCase -> ["--ignore-case"]
        domain.MatchCase -> []
      }
      let arguments =
        list.flatten([
          [int.to_string(limit + 1), "--regexp=" <> pattern],
          glob,
          letter_case,
          ["--", file(path)],
        ])
      #(with_arguments(search, arguments), file_seconds)
    }
    domain.Write(path:, content:) -> #(
      with_arguments(write, [file(path), content]),
      file_seconds,
    )
    domain.Edit(path:, old:, new:) -> #(
      with_arguments(edit, [
        file(path),
        old,
        new,
        int.to_string(string.code_unit_size(old)),
      ]),
      file_seconds,
    )
    domain.Bash(command:, seconds:) -> #(command, seconds)
    domain.Start(command:) -> #(
      with_arguments(processes.script(processes.Begin), [
        command,
        int.to_string(processes.running_limit),
        int.to_string(processes.segment_bytes),
        processes.supervisor_script(),
      ]),
      file_seconds,
    )
    domain.Processes -> #(processes.script(processes.List), file_seconds)
    domain.Output(id:) -> #(on_process(processes.Read, id, []), file_seconds)
    domain.Kill(id:) -> #(on_process(processes.Stop, id, []), file_seconds)
    domain.Await(id:, seconds:) -> #(
      on_process(processes.Wait, id, [int.to_string(seconds)]),
      seconds + wait_spare_seconds,
    )
  }
}

/// For the reading after a wait.
const wait_spare_seconds = 10

fn on_process(script: processes.Script, id: Int, more: List(String)) -> String {
  with_arguments(processes.script(script), [
    int.to_string(id),
    int.to_string(processes.reading_bytes),
    ..more
  ])
}

pub fn look_command(process: Int, line: String) -> String {
  with_arguments(processes.look, [int.to_string(process), line])
}

/// A script with quoted positional arguments.
pub fn with_arguments(script: String, arguments: List(String)) -> String {
  "set -- " <> string.join(list.map(arguments, quote), " ") <> "\n" <> script
}

/// Inside single quotes bash reads everything as text but the quote itself.
/// The quote is escaped code point by code point: `string.replace` works on
/// graphemes and leaves a quote that a combining mark or a joiner follows.
fn quote(text: String) -> String {
  let escaped =
    string.to_utf_codepoints(text)
    |> list.map(fn(point) {
      case string.utf_codepoint_to_int(point) {
        // The code point of the single quote.
        39 -> "'\\''"
        _ -> string.from_utf_codepoints([point])
      }
    })
  "'" <> string.concat(escaped) <> "'"
}

/// Programs take `-` for standard input even after `--`.
pub fn file(path: String) -> String {
  case <<path:utf8>> {
    <<"-":utf8, _:bytes>> -> "./" <> path
    _ -> path
  }
}
