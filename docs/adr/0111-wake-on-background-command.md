# ADR-0111: Wake on a background command

Status: accepted 2026-12-26. Extends [ADR-0102](0102-background-processes.md).

## Context
A build may take longer than a turn. A server may print that it is ready and never end. Waiting with `process` ties up an engine worker in either case.

## Decision
The tool `wake` takes a process number and optionally a line of literal text. The agent can end its turn. When the process ends or its output contains that text, the hub sends one message to the same conversation. The message marks command output as outside data.

Only the person's own agent on their main sandbox can ask. Turns paid by an API key, comparisons and one-turn sandboxes cannot. No approval is needed: the destination is fixed and the wake fires once. The hub checks again whether work may start for the person.

PostgreSQL keeps the wake and then its first message. The turn and tool call identify the wake. Every delivery uses the same request key and text, even after a restart or a lost reply.

When a person stops a turn through the web, MCP or chat, the hub ends all open wakes in that conversation and discards their pending messages. A wake left by a finished turn has no separate cancel action. Restoring a backup ends all open wakes so none can start work on its own.

After checking permission, the hub checks that the wake is still open immediately before sending. This check and inbox acceptance are separate: Stop can still race with acceptance in that gap. A wake cannot create a conversation if erasure removed it. Once accepted into a running turn's inbox, the message survives Stop like any other [unread message](../CODE.md#database).

Only the launcher token can call `POST /v1/sandboxes/{name}/looks`. It runs a command without starting a stopped sandbox or changing hosts. An ordinary administrator command could give a running process the operator's full host list instead of the narrower list of its agent. A look counts as activity but does not consume output.

## Alternatives
- **Wait in the engine.** A restart would lose the watch.
- **Push from the launcher.** That would require state there and support in each driver.

## Consequences
- At most 8 open wakes per person and 20 per conversation in 24 hours, including those already sent. This bounds chains of turns that wake each other.
- The hub checks up to 200 wakes per pass, with about three seconds between passes. Unchecked wakes come first, then the least recently checked, even after a failed look. A watch expires after 24 hours. Looks are sequential, so a hung sandbox delays the others.
- Only the two kept output segments are searched. A burst can displace a match before the next look.
