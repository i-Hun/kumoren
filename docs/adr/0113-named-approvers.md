# ADR-0113: A rule names who may allow a tool, and a person can be given an agent

Status: proposed 2026-12-26, together with its code. Needed by [#452](https://github.com/i-Hun/kumonren/issues/452). Builds on [ADR-0034](0034-approval-card-and-scopes.md), [ADR-0054](0054-rights-of-a-person.md) and [ADR-0079](0079-autonomy.md).

## Context
Only the person whom an agent works for could answer its question, and the level of autonomy was one for every tool. A company wants some calls allowed by somebody else, such as whoever owns the production database. An agent could be shared with a team or the company, and the web had no way to choose a person.

## Decision
1. **A rule is a tool and the people who may allow it.** The tool is `server/tool`, `server/*` or `send`. The rule of a tool counts before the one of its server.
2. **A named tool is asked about at every level.** Without rules nothing changes: the default stays full autonomy. A rule only takes away.
3. **Only the named people answer.** The person of the conversation sees whom they wait for, and can answer only when they are among them. The others find the call on the page Approvals, with its exact arguments and for whom it is. To anybody else it does not exist.
4. **Only an administrator writes rules,** in the web and in `/api/v1`, never a program's key or a tool of an agent. Each change is in the action log, as each answer already is.
5. **One question, one set of people.** A list or plan whose calls have different people is refused, and the agent is told to make one file for each.
6. **A question that was asked keeps its people,** also when the rule changes meanwhile.
7. **Sharing with a person** is sharing with their own scope, `personal/<id>`, as the Skill Hub already stores it. The page of a skill or agent offers the people by name.

## Alternatives
- **Rules in the settings of the installation.** As safe, but the people change, and each change would restart the hub.
- **Rules for each team.** More to look at. It can come under this one.
- **Let a personal agent be shared.** Its author publishes it without a second person, and it would then tell an agent what to do with somebody else's rights. It stays theirs alone ([ADR-0054](0054-rights-of-a-person.md)).

## Consequences
- Nobody is told in chat that a call waits for them. The menu of the web counts them, and after `KUMONREN_APPROVAL_SECONDS`, one hour unless set, the answer is no.
- A rule whose people are all shut out lets nobody allow the tool, until an administrator changes it.
- A turn of another person shows its arguments to the approver, who otherwise could not read the conversation.
- All hubs have to be new before the first rule: an old hub asks the person of the conversation.
