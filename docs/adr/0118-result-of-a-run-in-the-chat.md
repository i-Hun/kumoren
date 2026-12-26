# ADR-0118: The result of a run goes to the chat

Status: proposed 2026-12-26 with its code. Builds on [ADR-0094](0094-work-that-starts-at-a-time.md) and [ADR-0055](0055-mattermost-direct-messages.md).

## Context
Work that starts by itself answers in a web conversation that nobody is looking at.

## Decision
A trigger keeps its results in the conversation, or also sends them to the chat of its person: always, or unless the agent answers `NOTHING TO REPORT`. An installation has one chat, so the chat and the web are the places.

The message of the run is kept as a post of the chat that waits for its result, so the same pass sends it, once, with its cards. The result names the trigger. It goes only while the account is linked to the person and, for a team, while they are in it.

A send that fails is tried again for six hours. A chat that waits for the person to write first has no limit. The run says what became of it: waiting, delivered, nothing to report, or failed with a code.

## Alternatives
- **A sender of its own** for runs: a second copy of the checks, cards and files of the chat.
- **A choice of any channel:** the bot writes only to one account.

## Consequences
- Data of another program can make the agent answer `NOTHING TO REPORT`. The run and its conversation stay.
- A run that joins work already running in a conversation is not sent; the run says so.
