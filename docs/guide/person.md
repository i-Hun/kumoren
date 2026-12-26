# Use Kumonren

Open the address that your company gave you and sign in. On your own computer it is <http://127.0.0.1:4000/app/> with the token from the install.

## Chat

- **New conversation:** say what the agent should do. Choose your personal agent or the agent of a team, and the model if there are several. A conversation keeps its model.
- **While it works** you can send a correction, or press **Stop**.
- **Dictate** with the microphone button, if your operator set up dictation.
- **Under the message box** you see the state and what the conversation has cost.
- The menu of a conversation renames it or removes it from your list. Removing hides it; it deletes nothing.

Sometimes the agent asks a question with a few answers. Pick one or write your own. Without an answer before the time shown, it goes on with the default.

## Your instructions

Set tone, language and habits in **Your instructions** (`/app/instructions`, up to 4,000 characters). Only your personal agent receives them, starting with your next message. They grant no rights or exemptions from questions. Earlier versions remain available.

## Wiki

**Wiki** (`/app/wiki`) is off by default. When your administrator and you turn it on, a paid model collects dated quotes from new private messages and personal notes into project and person pages. Only you and your personal agent can read them. Follow a source, correct or remove a statement, or pause collection without hiding pages. The last run shows changes and tokens. Open a changed page by title while it still cites the source. Nothing goes to a team automatically.

## Approvals

Your company decides what agents ask first. By default they ask almost nothing: they change, send and delete through their tools on their own.

When one asks, the card shows exactly what would be done. **Approve** allows that, once. **Deny** refuses it. A list or plan of calls is approved as a whole.

## Your accounts

In **Your accounts** (`/app/connections`), connect, disconnect or skip tools that act as you, such as GitLab. The agent can see only what you can see.

## Files

Attach files with the paper clip and ask about them. Results come back as files under the answer. A file may have 10 MB, a message 10 files, and all your files together 1 GB. Attaching works only where your agent has a sandbox.

## Skills

Skills give agents instructions for specific jobs, sometimes with tables or templates.

- Find available skills or write yours in **Skills** (`/app/skills`). **Import skills** creates drafts from a repository commit or archive.
- New versions start as drafts. **Send to review**. The publisher (you for personal skills) selects **Publish**, then **Put in use**.
- To change somebody else's skill, open it and **Propose a change**. The answer is under **Proposed changes**.
- After work with several steps your agent may suggest a skill. Nothing is saved until you press **Keep for me**; with the agent of a team you can also send it to the team for review. The suggestion shows in the web only.
- You can share a skill that you publish with a team.

## Agents

An agent’s text defines one job, its tools and skills. Your permissions still apply.

- **New conversation:** choose it under **Written agent**. A conversation keeps its agent.
- **Agents** (`/app/agents`) lists them and lets you write your own. The list beside the text adds tools and skills, and **Save draft** shows what the check finds.
- **Start from** a template to get a ready text: `coder`, `on-call` or `planner`. The draft says which of its tools are not here. A later version of Kumonren does not change your agent.
- Review, publish and restore versions as for skills.

## Memory

Ask your personal agent to remember something, and it can find it in later conversations. The agent of a team only reads memory. After a tool has brought outside text into the conversation, you are asked before it remembers. This works only where your operator has set up memory.

**Memory** shows what is kept about you and who each record is from. Search, add, correct or delete your records there. **Share** copies one into a team, whose members then see it. Who shared a copy, and whoever leads the team, may correct or delete it. **Export** saves the list as a file. Search works only where your operator has set up memory.

## Team board

A team lead or administrator adds people to a team under **Teams**. Each team has a board.

1. **New task:** a title, what to do, and who does it: a member or the agent.
2. For the agent choose the mode. **Classic** is one turn. **Goal** works until a check passes: you give the criterion and, if you like, a command, a cycle limit, a budget and a deadline ([ADR-0076](../adr/0076-classic-and-goal-cards.md)).
3. **Waits for** holds a task back until others are done.
4. **Start** it, or **Schedule** it for later.

A task in review waits for a person: **Accept** it, or **Send back** with what to change. Where agents ask nothing, a task of an agent ends without review.

## Spend

**Spend** (`/app/spend`) shows what your requests cost by conversation, model, day or month, for all time or a recent span, and saves it as CSV. The cost is estimated from tokens and your company's prices. A lead sees their team too. A limit may be of a day or a month (UTC), after which it starts over. From 80% of a limit the menu and the start page warn you.

## Schedules and events

**Schedules and events** (`/app/schedules`) starts an agent without you: once, again and again by a cron expression in a time zone, or when another program sends an event. Each start is a message from you, with your rights and limits; its result can go to your chat. The page shows the past starts, pauses and removes. For events it shows the program's address and secret once. Your agent can also schedule, if asked.

**Review every pull request.** Connect the forge in **Your accounts** and allow **Work while you are away**. Create an event trigger specifying what to review and where to reply (in the pull request). Set **Only when this field** as follows:

| Forge | Check | Field, values | In the forge |
|---|---|---|---|
| GitHub | HMAC in `x-hub-signature-256` | `action`: `opened, reopened, synchronize` | Webhook for pull requests, `application/json`, the secret |
| GitLab | Secret in `x-gitlab-token` | `object_attributes.action`: `open, reopen, update` | Webhook for merge requests, the secret token |

## Action log

**Action log** (`/app/audit`) says who did what, the newest first. An administrator reads all of it, a lead of a team what is of their team, from the page of the team. Choose a person, an action or days, and **Download** saves your choice. It holds no secrets or message text, and records its own reading.

## Elsewhere

- **Mattermost, Slack, Telegram, Discord, Microsoft Teams or WhatsApp:** open `/app/mattermost`, get a code and send `link CODE` to the bot of Kumonren. Then ask there, answer approvals with `approve CODE` or `deny CODE`, and write `stop` to stop. WhatsApp lets the bot write only within 24 hours of your last message: what comes later waits until you write.
- **Work while you are away** (`/app/background`) lets agents finish what you asked for after your browser is closed.
- **Keys for programs** (`/app/keys`) let your scripts ask your agent. The same page takes an address that hears when work in any of your conversations ends or waits for you.
