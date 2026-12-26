//// What `kumonren help` prints.

pub const text =
  "A client of a Kumonren hub for a terminal and for scripts. `kumonren` below is
`gleam run --` in apps/cli, or the image of deploy/app.Dockerfile with APP=cli.

  kumonren login URL [--key]           sign in: in the browser, or with a token or key
  kumonren logout
  kumonren snapshot PROJECT            save a local tree and print its ID
  kumonren rollback PROJECT ID         restore it and keep the displaced tree
  kumonren send CONVERSATION TEXT      send a message and show the reply as it comes
  kumonren follow CONVERSATION         show the turn of the latest message
  kumonren show CONVERSATION           the whole conversation
  kumonren list                        your conversations, the latest first
  kumonren stop CONVERSATION           stop what runs
  kumonren approve CONVERSATION CARD DIGEST    allow the call of a card, once
  kumonren deny CONVERSATION CARD DIGEST       refuse it
  kumonren answer CONVERSATION QUESTION TEXT   answer a question of the agent
  kumonren spend                       what you spent and your limit
  kumonren acp                         serve a code editor (Agent Client Protocol)

Options
  --project PROJECT      send root AGENTS.md, @file:path and MCP @url:https://... requests
  --team NAME            ask the agent of this team
  --model NAME           the model of a new conversation, for `send` and `acp`
  --cursor TEXT          the next page of `list`
  --json                 print the answers of the API, one JSON value a line
  --no-wait              send, and do not wait for the reply
  --idempotency-key KEY  a repeat of `send` with the same key stores nothing twice
  --                     what follows is text, also if it begins with --

PROJECT is an absolute local path. Stop other writers. Snapshot includes ignored
files except root .git. Only project sends use KUMONREN_SEND_HOOK, an optional
trusted executable outside PROJECT. See docs/guide/local-project.md.

A script needs no `login`: set KUMONREN_URL and KUMONREN_TOKEN (the local token or
a key). A key sends, reads and stops in its own conversations; it answers no card
and no question, lists no conversations and reads no spend.

Exit codes
  0  done; after send and follow, the turn has an answer
  1  the hub refused, or answered in a way this client cannot read
  2  wrong usage
  3  the turn waits for your yes or your answer
  4  the turn failed
  5  the turn was stopped
  6  not signed in
  7  no answer from the hub; the request may still have been done"
