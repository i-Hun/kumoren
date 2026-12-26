# ADR-0115: A review by event, and notices for a person

Status: proposed 2026-12-26 with its code. Builds on [ADR-0094](0094-work-that-starts-at-a-time.md) and [ADR-0067](0067-notifications-for-programs.md). [#455](https://github.com/i-Hun/kumonren/issues/455).

## Context
A forge sends an event for every change of a pull request: opened, labelled, closed. A trigger started the agent on each, and each start costs a model. Other systems learned of the end of a turn only for conversations of an API key and for the board of a team.

## Decision
1. **A trigger of events may be narrowed** to one field of the JSON body and up to 20 values, such as `action` and `opened`, or `object_attributes.action` and `open`. Another event is answered `ignored`: it makes no run and calls no model. A body without the field is another event; a body that is not JSON is refused, or a wrong setting of the sender would look like a quiet day. The check of the sender comes first. Nothing here knows a forge.
2. **The review itself is ordinary work.** The agent reads and writes through the MCP server of the forge, with the account of the person and at the [level](0079-autonomy.md) of the installation.
3. **A person may name one address for their conversations**, on the page of the keys or with `PUT /api/v1/notifications`. It hears `turn.done`, `turn.failed`, `turn.stopped` and `turn.waiting` of every conversation that they own: written in the web or a chat, started by a trigger, or of a key of theirs, which then hears it too. A conversation with the agent of a team tells nobody once its owner has left the team. A part that a turn split off tells nobody: the turn of the lead does.
4. **The message is that of ADR-0067** without `key_id`, and with `team` for the agent of a team: ids and the name of the conversation, never a text. The hosts, the signature, the day of tries and the list of what was missed are the same.
5. **The address ends with the access.** Shutting a person out switches it off, an erasure removes it, and a restore switches every address off. An erased conversation takes its notices with it.

## Alternatives
- **A check for GitHub and one for GitLab.** Three settings cover the checks and one filter the events, also of a system that nobody here has heard of.
- **The agent reads each event and decides.** Every label would cost a model call.
- **A script before the model.** It does not see the event and needs a sandbox.
- **One address of the installation for all conversations.** An administrator would learn who talks when; a person may only learn of their own.

## Consequences
- A filter has one field. An event that needs two conditions is narrowed by one, and the agent decides the rest.
- The turn of a person with an address locks that address at its end, as the turn of a key does.
- All hubs have to be new before a person sets an address: an older one gives up its notices.
- Erasing a conversation leaves gaps in the numbers of an address.
