//// Public entry of the agent loop. Other packages import only this file.

import agent_loop/compare_reports/handler as compare_reports
import agent_loop/compare_reports/prompt
import agent_loop/domain
import agent_loop/ports
import agent_loop/prepare_request/handler as prepare_request
import agent_loop/run_turn/calls
import agent_loop/run_turn/domain as turn
import agent_loop/run_turn/handler as turn_handler
import agent_loop/run_turn/processes
import agent_loop/sandbox_tools/catalog
import agent_loop/sandbox_tools/commands
import agent_loop/sandbox_tools/files
import agent_loop/sandbox_tools/handler as sandbox_handler
import agent_loop/sandbox_tools/ports as sandbox
import agent_loop/sandbox_tools/processes as background
import agent_loop/sandbox_tools/view_image
import agent_loop/tools
import agent_loop/wire
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}

/// The names of the two reports to compare. A change counts from A to B.
pub type Task =
  domain.Task

/// One message of the transcript. Read it with `read_message`.
pub type Message =
  ports.Message

/// A call that the model wrote.
pub type ToolCall =
  ports.ToolCall

/// Why a port gave no result: `unavailable` or `denied`.
pub type PortError =
  ports.PortError

/// A checked answer. `answer_json` gives its public part; `draft` is private
/// text for a person.
pub type Answer =
  domain.Answer

/// Why the final text of the turn is no answer. It holds no text of the model.
pub type Refusal =
  domain.Refusal

/// The reports are named, not read: the model reads them with `report_tool`.
pub fn task(report_a report_a: String, report_b report_b: String) -> Task {
  domain.Task(report_a:, report_b:)
}

/// `arguments` is JSON text as the model wrote it, so it may be invalid.
pub fn tool_call(
  id id: String,
  name name: String,
  arguments arguments: String,
) -> ToolCall {
  ports.ToolCall(id:, name:, arguments:)
}

/// The outcome may be unknown. Repeat only with the same request key.
pub fn unavailable() -> PortError {
  ports.Unavailable
}

/// A clear no. From `complete` the loop knows the codes of used-up limits and
/// of a context that is too large; any other ends the turn with
/// `TurnModelDenied`.
pub fn denied(code code: String) -> PortError {
  ports.Denied(code)
}

/// None when the outcome may be unknown.
pub fn denied_code(error: PortError) -> Option(String) {
  case error {
    ports.Denied(code:) -> Some(code)
    ports.Unavailable -> None
  }
}

/// The messages as the hub takes them. An image is only its name.
pub const messages_json = wire.messages_json

/// The same instruction when the hub reconstructs the selected request.
pub const summary_instruction = prepare_request.instruction

/// The definitions in the function format of OpenAI. The mode of a tool is not
/// in it.
pub fn tools_json(tools: List(TurnTool)) -> String {
  list.map(tools, fn(tool) {
    ports.Tool(tool.name, tool.description, tool.parameters)
  })
  |> wire.tools_json
}

/// The first messages of the turn.
pub const report_messages = prompt.messages

/// The tool that reads a report. Its schema allows only the two of the task.
pub fn report_tool(task: Task) -> TurnTool {
  let ports.Tool(name:, description:, parameters:) = prompt.tool(task)
  shared_tool(name, description, parameters)
}

/// Why a call of `report_tool` asks for no report of the task.
pub type InvalidReportRequest =
  compare_reports.InvalidRequest

/// What to tell the model.
pub const report_request_to_string = compare_reports.invalid_request_to_string

/// The report that a call of `report_tool` asks for.
pub const requested_report = compare_reports.requested

/// Checks the final text of the turn against its journal.
pub fn report_answer(
  task: Task,
  entries entries: List(TurnEntry),
  text text: String,
) -> Result(Answer, Refusal) {
  compare_reports.handle(task, calls.messages(entries), text)
}

/// A stable code for logs and the hub.
pub const refusal_code = domain.refusal_code

/// The public part of an answer. The private draft is not in it: send
/// `answer.draft` separately.
pub const answer_json = wire.answer_json

/// What the hub planned for the next request: `ready`, or `summarize` first.
pub type Prepared =
  prepare_request.Prepared

/// Takes the messages, which fit.
pub const ready = prepare_request.Ready

/// `source` has to be retold within `tokens`; at most `bytes` of the text in a
/// JSON message are kept. `through` names the part of the history that it
/// replaces.
pub fn summarize(
  through through: Int,
  source source: List(Message),
  tokens tokens: Int,
  bytes bytes: Int,
) -> Prepared {
  prepare_request.Summarize(through:, source:, tokens:, bytes:)
}

/// The next model request. Older steps are retold first if they do not fit.
pub fn prepare_request(
  prepare prepare: fn() -> Result(Prepared, PortError),
  summarize summarize: fn(Int, List(Message)) -> Result(String, PortError),
  record record: fn(Int, String) -> Result(Nil, PortError),
) -> Result(List(Message), PortError) {
  prepare_request.handle(prepare_request.Ports(prepare:, summarize:, record:))
}

/// One line of the journal of a turn. Read it with `read_entry`.
pub type TurnEntry =
  turn.Entry

/// What the model is told about a tool, and how its calls run.
pub type TurnTool =
  tools.Tool

/// One reply of the model.
pub type Completion =
  turn.Completion

/// Why the model stopped writing: `stopped`, `tool_use` or `length_limit`.
pub type Finish =
  turn.Finish

/// What `complete` has to send. `number` counts the replies of the turn from 1,
/// so it is the same after a restart.
pub type ModelRequest =
  turn.ModelRequest

/// What people want from a running turn. The loop asks before each request and
/// each batch of calls.
pub type Control =
  turn.Control

/// What became of one call. The loop finds the call by its id.
pub type ToolReport =
  tools.ToolReport

/// All that a turn needs from outside. The loop has no clock and no network.
pub type TurnPorts =
  turn.Ports

/// What happens to the calls that did not start yet when a person sends a
/// correction.
pub type SteerPolicy =
  turn.SteerPolicy

/// They are skipped, and the model reads the correction at once.
pub const skip_batches = turn.SkipBatches

/// The correction waits until all calls of the reply are done.
pub const finish_batches = turn.FinishBatches

/// The tools and the limits of one turn.
pub type TurnConfig =
  turn.Config

/// How one run of a turn ended.
pub type TurnEnd {
  TurnFinished(text: String)
  TurnStopped
  TurnPaused
  TurnWaitingForHuman
  TurnBudgetExhausted(code: String)
  TurnRequestLimitReached
  TurnContextTooLarge
  TurnOutputLimitReached
  TurnModelUnavailable
  TurnModelDenied(code: String)
  TurnJournalLost(PortError)
}

/// `entries` is the whole journal as far as it was recorded.
pub type TurnResult {
  TurnResult(end: TurnEnd, entries: List(TurnEntry))
}

/// Start or resume ONE turn, not a whole session: `request_limit` counts
/// every assistant answer in `entries`.
pub fn run_turn(
  ports: TurnPorts,
  config: TurnConfig,
  entries: List(TurnEntry),
) -> TurnResult {
  let result = turn_handler.run(ports, config, entries)
  let end = case result.outcome {
    turn.Finished(text) -> TurnFinished(text)
    turn.Stopped -> TurnStopped
    turn.Paused -> TurnPaused
    turn.WaitingForHuman -> TurnWaitingForHuman
    turn.BudgetExhausted(code) -> TurnBudgetExhausted(code)
    turn.Failed(turn.TooManyRequests) -> TurnRequestLimitReached
    turn.Failed(turn.ContextTooLarge) -> TurnContextTooLarge
    turn.Failed(turn.OutputLimitReached) -> TurnOutputLimitReached
    turn.Failed(turn.ModelUnavailable) -> TurnModelUnavailable
    turn.Failed(turn.ModelDenied(code)) -> TurnModelDenied(code)
    turn.JournalLost(error) -> TurnJournalLost(error)
  }
  TurnResult(end:, entries: result.entries)
}

/// `record` appends entries and corrections atomically, keyed by prior count.
pub fn turn_ports(
  complete complete: fn(ModelRequest) -> Result(Completion, PortError),
  record record: fn(Int, List(TurnEntry), List(#(Int, String))) ->
    Result(Nil, PortError),
  execute execute: fn(List(ToolCall)) -> List(ToolReport),
  control control: fn() -> Control,
  steering steering: fn() -> Result(List(#(Int, String)), PortError),
  steer_policy steer_policy: SteerPolicy,
) -> TurnPorts {
  turn.Ports(complete:, record:, execute:, control:, steering:, steer_policy:)
}

/// `request_limit` counts all replies in the journal, also those from before a
/// restart. A request asks for less than `max_output_tokens` when
/// `context_window` has no room for so many.
pub fn turn_config(
  tools tools: List(TurnTool),
  request_limit request_limit: Int,
  context_window context_window: Int,
  max_output_tokens max_output_tokens: Int,
) -> TurnConfig {
  turn.Config(tools:, request_limit:, context_window:, max_output_tokens:)
}

/// A tool that only reads: its calls may run at the same time.
pub fn shared_tool(
  name: String,
  description: String,
  parameters: json.Json,
) -> TurnTool {
  tools.Tool(name:, description:, parameters:, mode: tools.Shared)
}

/// A tool with an effect.
pub fn exclusive_tool(
  name: String,
  description: String,
  parameters: json.Json,
) -> TurnTool {
  tools.Tool(name:, description:, parameters:, mode: tools.Exclusive)
}

/// An exclusive tool whose calls are recorded by the one who serves them.
pub fn recorded_tool(
  name: String,
  description: String,
  parameters: json.Json,
) -> TurnTool {
  tools.Tool(name:, description:, parameters:, mode: tools.Recorded)
}

/// Each call in its own process; `stop` kills the unfinished ones.
pub const execute_in_processes = processes.execute

/// The mode of a `shared_tool`.
pub const shared = tools.Shared

/// The name of a finish in the events that the hub gets.
pub const finish_reason = wire.finish_reason

/// The name of an outcome in the events that the hub gets. An image counts as
/// "returned", a call that waits for a person as "held".
pub const report_outcome = wire.report_outcome

/// Takes the text, the reasoning, the calls and how the reply ended.
pub const completion = turn.Completion

/// The model ended its reply by itself.
pub const stopped = turn.Stop

/// The model wants its calls run. The loop goes by the calls of the reply, not
/// by this word.
pub const tool_use = turn.ToolUse

/// The output limit cut the reply. None of its calls run.
pub const length_limit = turn.Length

/// Nobody asked for anything.
pub fn continue_turn() -> Control {
  turn.Continue
}

/// Ends the turn. The calls that did not start get a result that says so.
pub fn stop_turn() -> Control {
  turn.StopRequested
}

/// Leaves the open calls without a result, so that the same journal can go on.
pub fn pause_turn() -> Control {
  turn.PauseRequested
}

/// Takes the id of the call and the content.
pub const returned = tools.Returned

/// Takes the id of the call, the content and the name of the image.
pub const showed = tools.Showed

/// Takes the id of the call and a text for the model. After an error of an
/// exclusive tool the later calls of the reply do not run.
pub const errored = tools.Errored

/// Takes the id of a call that a stop ended or kept from starting. It may have
/// had an effect.
pub const aborted = tools.Aborted

/// Takes the id of a call that did nothing: it waits for a person, and the turn
/// ends with `TurnWaitingForHuman`.
pub const needs_human = tools.NeedsHuman

/// Takes the text. So does `user_message`.
pub const system_message = ports.System

pub const user_message = ports.User

/// Takes the text, the reasoning ("" means none) and the calls.
pub const assistant_message = ports.Assistant

/// Takes the id of the call, the content and the name of the image it shows.
pub const tool_result_message = ports.ToolResult

/// Calls the function for the kind of the message, with the values that its
/// constructor takes.
pub fn read_message(
  message: Message,
  system system: fn(String) -> a,
  user user: fn(String) -> a,
  assistant assistant: fn(String, String, List(ToolCall)) -> a,
  tool_result tool_result: fn(String, String, Option(String)) -> a,
) -> a {
  case message {
    ports.System(text) -> system(text)
    ports.User(text) -> user(text)
    ports.Assistant(text, reasoning, calls) -> assistant(text, reasoning, calls)
    ports.ToolResult(call_id, content, image) ->
      tool_result(call_id, content, image)
  }
}

/// Takes a message of the transcript.
pub const said = turn.Said

/// Takes the id of a call that is about to run. Without a result later its
/// outcome is unknown.
pub const dispatched = turn.Dispatched

/// Takes the id of a started call that did nothing yet, because a person has to
/// answer first.
pub const held = turn.Held

/// How an adapter stores a journal entry.
pub fn read_entry(
  entry: TurnEntry,
  said said: fn(Message) -> a,
  dispatched dispatched: fn(String) -> a,
  held held: fn(String) -> a,
) -> a {
  case entry {
    turn.Said(message) -> said(message)
    turn.Dispatched(call_id) -> dispatched(call_id)
    turn.Held(call_id) -> held(call_id)
  }
}

// The base tools.

/// What a command left behind when it ended or was stopped.
pub type SandboxOutput =
  sandbox.Output

/// Why there is no output of a command.
pub type SandboxFailure =
  sandbox.Failure

/// Whether the text of a tool result says that the call may have had an effect.
/// It knows the texts of this package, also those of a crashed tool and of a
/// restart.
pub const sandbox_outcome_unknown = turn.uncertain

/// The tools that read, search, write, edit and run commands.
/// `run_sandbox_tool` runs their calls.
pub const sandbox_tools = sandbox_handler.tools

/// Whether the call asks to start a background process.
pub const starts_process = sandbox_handler.starts_process

/// Inspect a background process without consuming output for the process tool.
pub const look_command = commands.look_command

/// Whether the line matched, the state and the latest output.
pub const parse_look = background.parse_look

pub type LookError =
  background.LookError

/// Exit code when the process directory no longer exists.
pub const no_process = background.no_process

/// `run` runs the text of a command in the sandbox for so many seconds.
pub fn run_sandbox_tool(
  run: fn(String, Int) -> Result(SandboxOutput, SandboxFailure),
  call: ToolCall,
) -> ToolReport {
  sandbox_handler.run(sandbox.Sandbox(run:), call)
}

/// For a model that sees images.
pub const view_image_tool = catalog.view_image

/// `keep` gives what the hub decided about the bytes: the type and the name of
/// the image, or a refusal, which the model reads behind the path.
pub fn run_view_image(
  run: fn(String, Int) -> Result(SandboxOutput, SandboxFailure),
  keep: fn(BitArray) -> Result(#(String, String), refusal),
  refusal_to_string: fn(refusal) -> String,
  call: ToolCall,
) -> ToolReport {
  view_image.run(sandbox.Sandbox(run:), keep, refusal_to_string, call)
}

/// Why a file was not read or not written as asked.
pub type FileProblem =
  files.FileProblem

/// What to tell the model.
pub const file_problem_to_string = files.problem_to_string

/// Takes `run` as above, the path and the most bytes to read.
pub const read_sandbox_file = files.read

/// Takes `run`, the path and the bytes. After an error a part may be there.
pub const write_sandbox_file = files.write

/// `text` holds standard output and errors together.
pub fn sandbox_output(
  text text: String,
  exit_code exit_code: Int,
  ending ending: sandbox.Ending,
  extent extent: sandbox.Extent,
) -> SandboxOutput {
  sandbox.Output(text:, exit_code:, ending:, extent:)
}

/// How a command ended: by itself, or because its time was over.
pub const exited = sandbox.Exited

pub const timed_out = sandbox.TimedOut

/// Whether the sandbox kept all of the output or dropped the end of it.
pub const whole = sandbox.Whole

pub const cut = sandbox.Cut

/// The command may have run.
pub const sandbox_unavailable = sandbox.Unavailable

/// The command did not run, because no sandbox does.
pub const sandbox_not_running = sandbox.NotRunning

/// Takes the reason, which the model reads.
pub const sandbox_refused = sandbox.Refused

/// The notice about a cut reply, journaled as a message of the user.
pub const cut_reply_text = turn.cut_reply_text
