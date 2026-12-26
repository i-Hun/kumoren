# Move from another platform

One command takes a file and adds its people, conversations, chat links, tasks and skills. It reads no database of another platform: write the file from yours.

```sh
hub import /dev/stdin < export.json    # `hub` as in operator.md
```

Make the [teams](operator.md#people-and-teams) first, and import before people use the installation: other work that writes the action log waits while the command runs. It prints a report: for each section how many records the file has, how many were moved, were here already or were left out, and why each was left out. It is one transaction. If it stops, or the report does not add up, nothing is imported.

A later file with the same `source` adds what is new. Records are known by their ids in the file, so keep them. An import changes nothing that is here: it closes no task, replaces no skill and adds no message to a conversation that somebody has written in since.

## What it never does

- **It lets nobody in.** A person is known and waits: at their first sign-in `KUMONREN_ADMISSION` decides, as for anybody new. Who is `shut_out` stays out.
- **It gives no right.** Roles, keys and approvals are left out. A task's assignee sees the board only with a role in the team.
- **It starts nothing.** Imported turns are done, no task gets a goal or a schedule.
- **The bot answers nothing written before the import.**

## The file

All sections are optional. A field or section that is not here is refused.

```json
{
  "format": "kumonren-import",
  "version": 1,
  "source": "old-platform",
  "people": [
    {"id": "ann", "issuer": "https://login.example", "subject": "0a1b",
     "name": "Ann", "shut_out": false}
  ],
  "conversations": [
    {"id": "c1", "person": "ann", "team": "support", "name": "mattermost",
     "title": "Printer", "messages": [
       {"id": "m1", "at": "2025-03-01T10:00:00Z",
        "text": "Where is it?", "answer": "On the second floor."}
     ]}
  ],
  "chat_links": [{"person": "ann", "account": "USER_ID_OF_THE_CHAT"}],
  "handled_posts": [
    {"post": "POST_ID", "channel": "CHANNEL_ID", "account": "USER_ID_OF_THE_CHAT"}
  ],
  "tasks": [
    {"id": "t1", "team": "support", "title": "Order toner", "body": "",
     "status": "done", "assignee": "ann", "result": "Ordered."},
    {"id": "t2", "team": "support", "title": "Fit it", "status": "open",
     "assignee": "agent", "waits_for": ["t1"]}
  ],
  "skills": [
    {"scope": "team/support", "name": "refunds", "author": "ann",
     "files": [{"path": "SKILL.md", "text": "---\nname: refunds\ndescription: Give money back.\n---\nAsk for the receipt.\n"}]}
  ]
}
```

- `issuer` and `subject` are the claims `iss` and `sub` of your [sign-in](operator.md#sign-in). The local user is `local` and `local`.
- A conversation without `team` is with the personal agent. `name` is optional: the bot of Mattermost continues the one named `mattermost`, if the person has none of that name yet. A message needs its answer. Follow-ups use the model in `KUMONREN_MODEL`.
- `status` of a task is `open`, `done` or `cancelled`. `assignee` is an id of `people` or `agent`.
- A task with the [evidence marker](person.md#team-board) can only be imported open, for the agent, with human review and criteria in the body.
- `scope` of a skill is `company`, `team/NAME` or `personal`, the author's own. It arrives as a draft and passes the usual check and review.

## From Hermes Agent

`import-hermes` takes what Hermes exports, for one person here. An id comes from `hub people`, or `local` without company sign-in. The person has to be here already.

```sh
hermes profile export NAME -o NAME.tar.gz   # on the computer with Hermes
hermes sessions export sessions.jsonl

hub import-hermes PERSON_ID /dev/stdin < NAME.tar.gz
hub import-hermes PERSON_ID /dev/stdin < sessions.jsonl
```

- **Skills** that the person or their agent made arrive as their own drafts and pass the usual check and review. Scripts are left out. The skills that come with Hermes are not taken.
- **Memory:** each entry of `MEMORY.md` and `USER.md` becomes a record of the person.
- **Conversations:** each session with the personal agent, a turn from a message of the person to their next one. Calls of tools, their results and reasoning are not taken. `KUMONREN_MODEL` answers further messages.
- **Not taken:** `SOUL.md` (write what should hold on the page **Your instructions**), scheduled jobs, settings and keys.

The report, the single transaction and a later export that adds what is new are as above.

