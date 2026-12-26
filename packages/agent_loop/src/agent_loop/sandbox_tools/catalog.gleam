//// Ported from oh-my-pi (MIT, © Mario Zechner, Can Bölük,
//// Stencil Labs, Inc.):
//// packages/coding-agent/src/tools/read.ts, commit 268d05b.
//// packages/coding-agent/src/tools/grep.ts, commit 268d05b.
//// packages/coding-agent/src/tools/write.ts, commit 268d05b.
//// packages/coding-agent/src/edit/schemas.ts, commit 268d05b.
//// packages/coding-agent/src/tools/bash.ts, commit 268d05b.
////
//// How the base tools are described to a model.

import agent_loop/sandbox_tools/domain
import agent_loop/tools.{type Tool, Exclusive, Shared, Tool}
import gleam/int
import gleam/json.{type Json}
import gleam/list

/// The tools that every model with a sandbox gets.
pub fn tools() -> List(Tool) {
  [
    Tool(
      name: "read",
      description: "Read a UTF-8 text file. Every line starts with its number and `|`, which are not part of the file. A long file ends with a note where to continue.",
      parameters: object(["path"], [
        #("path", text("File to read.")),
        #("offset", number("First line, from 1.", 1)),
        #("limit", number("Number of lines.", domain.read_lines)),
      ]),
      mode: Shared,
    ),
    Tool(
      name: "search",
      description: "Search the contents of files with a Perl regular expression, in directories too. Binary files and .git are skipped. Prints path:line:text, a long line is cut.",
      parameters: object(["pattern"], [
        #("pattern", text("Regular expression, matched within one line.")),
        #("path", text("File or directory. Default: the current directory.")),
        #("glob", text("Only files with such a name, for example *.md.")),
        #("ignore_case", field("boolean", "Default: false.", [])),
        #("limit", number("Number of matches.", domain.search_matches)),
      ]),
      mode: Shared,
    ),
    Tool(
      name: "write",
      description: "Create a file or replace all of it. Creates missing directories. To change a part of a file use edit.",
      parameters: object(["path", "content"], [
        #("path", text("File to write.")),
        #("content", text("All of the new content.")),
      ]),
      mode: Exclusive,
    ),
    Tool(
      name: "edit",
      description: "Replace one piece of text in a file. old_text must occur exactly once and match exactly, without the line numbers of read.",
      parameters: object(["path", "old_text", "new_text"], [
        #("path", text("File to change.")),
        #("old_text", text("Text to replace.")),
        #("new_text", text("Text to put there. Empty deletes old_text.")),
      ]),
      mode: Exclusive,
    ),
    Tool(
      name: "bash",
      description: "Run a bash command in the sandbox. For headless Chromium with Selenium, run `cat /usr/local/share/kumonren/browser.md` for an example. The network is closed but for hosts that an operator allowed; a refused request will not work later either. There is no standard input, and only files stay between calls unless a command runs in the background. Long output loses its middle.",
      parameters: object(["command"], [
        #("command", text("Command to run.")),
        #(
          "timeout",
          number(
            "Seconds, up to " <> int.to_string(domain.bash_seconds_limit) <> ".",
            domain.bash_seconds,
          ),
        ),
        #(
          "background",
          field(
            "boolean",
            "For a server or a long build: start it, do not wait, and follow it with process. It has no timeout. Default: false.",
            [],
          ),
        ),
      ]),
      mode: Exclusive,
    ),
    Tool(
      name: "process",
      description: "Follow commands that bash started in the background. read shows the output since the last read or wait; wait first waits for the end; stop ends the process and its children; list shows all. A stop or restart of the sandbox ends them. Before you start a command again after an unknown outcome, list.",
      parameters: object(["action"], [
        #(
          "action",
          field("string", "What to do.", [
            #("enum", json.array(["list", "read", "wait", "stop"], json.string)),
          ]),
        ),
        #("id", field("integer", "Number of the process. Not for list.", [])),
        #("timeout", number("Seconds that wait may take.", domain.wait_seconds)),
      ]),
      mode: Exclusive,
    ),
  ]
}

/// Offered apart from the base tools: only to a model that sees images.
pub fn view_image() -> Tool {
  Tool(
    name: "view_image",
    description: "Look at an image file: PNG, JPEG, WebP or GIF, up to 2 MB. The image itself follows the results of this reply. If you remove or retell this result, the image goes too.",
    parameters: object(["path"], [#("path", text("Image file to look at."))]),
    mode: Shared,
  )
}

fn object(required: List(String), fields: List(#(String, Json))) -> Json {
  json.object([
    #("type", json.string("object")),
    #("properties", json.object(fields)),
    #("required", json.array(required, json.string)),
    #("additionalProperties", json.bool(False)),
  ])
}

fn text(description: String) -> Json {
  field("string", description, [])
}

fn number(description: String, default: Int) -> Json {
  field("integer", description, [#("default", json.int(default))])
}

fn field(
  kind: String,
  description: String,
  more: List(#(String, Json)),
) -> Json {
  json.object(list.append(
    [#("type", json.string(kind)), #("description", json.string(description))],
    more,
  ))
}
