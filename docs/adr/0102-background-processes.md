# ADR-0102: Background processes in the sandbox

Status: accepted 2026-12-24. Extends the base tools of [ADR-0014](0014-kumonren-engine.md#base-tools-amended-2026-12-22) and the stop rule of [ADR-0041](0041-launcher-and-volumes.md).

## Context
A `bash` call ends with its command, after ten minutes at most. A server or a long build cannot be followed that way.

## Decision
- `bash` with `background` starts a command and returns its number. The tool `process` lists the processes, reads new output, waits for an end and stops one with its children.
- A process is a session of its own inside the sandbox, with a directory under `.kumonren/jobs`. It is made of ordinary commands, so the drivers and the launcher need no change. The sandbox refuses group signals, so members are found in `/proc` and signalled one by one.
- At most 8 run at once. The latest 500 KB to 1 MB of output of each are kept, and one reading shows up to 40 KB.
- It lasts until it ends, the agent stops it, a person stops the turn that started it, or the sandbox stops. A turn that the hub ends without an engine, such as one that waits for approval, leaves its processes until the sandbox stops. It does not keep an idle sandbox running.
- After a restart of the sandbox, the next `bash` call says once which processes were lost.
- A start is a tool call like any other: after an engine restart its outcome is unknown, it is not sent again, and the agent can list.

## Alternatives
- **A process service in the launcher.** It could keep a sandbox awake and push output, but needs state in the launcher and code for every driver.
- **Keep the sandbox awake while a process runs.** A forgotten server would hold its disk attachment and memory for good.

## Consequences
- Stop of a turn that started a process stops the sandbox, even if the process has already ended. Files remain.
- A build longer than the idle time needs the agent to wait for it, or `SANDBOX_IDLE_SECONDS` to be longer.
- [ADR-0111](0111-wake-on-background-command.md) adds a one-shot wake whose looks count as activity while the agent is away.
- The files are the sandbox's own: a command can change them, and the limit on the number binds only the tool.
