# ADR-0059: An agent of a team is one text file, kept like a skill

Status: proposed 2026-12-24, together with its code. The owner asked for the function; this page says how it works. Builds on [ADR-0053](0053-skill-is-text-files.md) and [ADR-0054](0054-rights-of-a-person.md). Changes [ADR-0016](0016-registry-in-hub-postgres.md) in one point: an agent is no kind of its own in the registry.

## Context
A team wants an agent for one job, for example "on-call": its own instruction, and only the tools and skills of that job. It has to be written, reviewed, released, taken back, shared and improved by other teams. The Skill Hub does all of this for text.

## Decision
1. **An agent is `AGENT.md`**: `name`, `description`, `tools`, `skills`, `hosts`, `image` and `size` at the top, the instruction below. A record of the Skill Hub whose text has `AGENT.md` and no `SKILL.md` is an agent. Draft, review, publishing, the version in use, rollback, sharing and proposals are the same steps, routes and tables as for skills.
2. **It has only what it names.** `send`, `ask` and `split_task` are tools of the hub, `sandbox` its place for files and commands, `jira/create_issue` one tool of an MCP server, `jira/*` all that the server offers. `company/tone` is a skill. `hosts` [narrows the network](0083-sandbox-hosts-per-team.md) of its sandbox, `image` and `size` [equip it](0068-sandbox-image-and-size-per-agent.md). A tool that the hub does not have stops the check.
3. **It gives no right.** A turn gets what the agent names and the person who asked may use, whichever is less. An MCP tool that asks a person still asks.
4. **A person names the agent in a message**, and it answers there from the next turn on. A turn that runs already goes on without it, and the message corrects that turn as any other does. Between turns the person can replace the agent or return to the base agent in the conversation settings. A conversation of a program key keeps its agent. In a conversation of a team the agent works with the servers and skills of that team and of the company, in a personal one with those of the person.
5. **A turn keeps its version.** The hub takes the version in use when the turn starts, writes it into the journal of the turn and signs it into the token. A new version answers the next message.

```markdown
---
name: on-call
description: Looks into an alert and files an issue.
tools: [monitoring/*, jira/create_issue]
skills: [team/ops/incident]
---
Look at the alert first. ...
```

## Alternatives
- **The kind `agent_profile` of the registry.** A list of its own, and a skill and an agent could share a name. It doubles twelve routes, their description and their tests, and adds a kind to every table of the Skill Hub.
- **A form with fields.** Easier to fill in. Two versions could not be compared as text, and every new field would need a table, a route and a screen. A screen can still write the file.
- **Rights of the agent itself**, a robot account. A person could then reach through the agent what they may not see.
- **The newest version at every step.** A turn could lose a tool in the middle, and nobody could say which text answered.

## Consequences
- In one scope a skill and an agent cannot have the same name.
- A hub tool added later has to be added to the list of the check, or no agent can name it. A test compares the two; the memory tools are left out on purpose.
- All hubs and engines have to be new before the first agent is chosen. An old engine does not know the instruction and would answer in its place, and an old hub does not know the limits.
- An agent cannot choose its model yet, that waits for [#227](https://github.com/i-Hun/kumonren/issues/227). It has no memory, no board and no schedule of its own.
