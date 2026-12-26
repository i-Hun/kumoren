# ADR-0112: A skill suggestion lives in the turn

Status: proposed 2026-12-26, together with its code. Needed by [#448](https://github.com/i-Hun/kumonren/issues/448). Builds on [ADR-0016](0016-registry-in-hub-postgres.md).

## Context
After work with several steps the agent can tell how it is done. A skill keeps that for the next time, but nothing may become a skill without a person.

## Decision
- The agent suggests with the action `suggest` of the tool `skills`. A suggestion is only that call in the history of the turn: the hub writes nothing, and there is no table for it.
- The hub composes `SKILL.md` and refuses what the check of submit and publish would refuse, so the agent can correct it.
- The conversation shows the call, with the whole text, as a card. A press keeps it with the requests about skills that people use already: for oneself it is put to use at once; in a conversation with the agent of a team it can also be sent to the review of the team.

## Alternatives
- **A draft in the registry at once.** Something would be saved that nobody asked to save.
- **A table of suggestions.** A second place for the text, with its own rights and deletion.

## Consequences
- The card is in the web UI only. Chat channels do not show it.
- A suggestion goes away with the history of its turn.
