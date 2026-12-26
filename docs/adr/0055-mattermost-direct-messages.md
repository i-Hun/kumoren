# ADR-0055: Mattermost is direct messages with a bot that the hub polls

Status: accepted 2026-12-23. For [#71](https://github.com/i-Hun/kumonren/issues/71).

## Context
A person should reach their personal agent from the company's Mattermost. Personal results must not reach others, and a confirmation is one record with the web ([ADR-0034](0034-approval-card-and-scopes.md)).

## Decision
The hub asks the REST API v4 every two seconds with the token of a bot. It reads and writes only direct channels of the bot and one account. Channels and group messages are never read or written.

- A person links their account with a one-time code from the web page `/app/mattermost`: `link <code>`. An account and a person have at most one link.
- A message opens a turn in the person's conversation `mattermost`, which the web shows too. The post id is the request key.
- If several models are offered, start the first message with `model: NAME` on its own line, then write the message on the next line. The bot lists the names if you omit the choice. With one model the line is optional. Only that first line is removed; attachments never choose a model. Later messages use the conversation's current model without the line. To change models, open the conversation on the web between turns. A missing, changed or unavailable choice is refused once without a charge.
- A message starts only if the provider confirms the person ([ADR-0022](0022-background-start-check-and-revocation.md#work-without-a-browser-built-2026-12-24)). Otherwise the bot gives one of three answers:
  - An administrator closed the access: the message is refused.
  - Sign in once: the message waits, however long, and starts after the sign-in.
  - The provider is silent: the message waits up to six hours of this silence, then it is refused.
- A waiting message stops its channel, so the order stays, and the bot says the reason once. Only `link <code>` passes. A message that is deleted in Mattermost does not start.
- The answer, the private draft, a stop, a failure and a confirmation card go back to that channel, only while the account is linked to the same active person. A card is answered with `approve <code>` or `deny <code>`; the first answer on either surface wins.
- The files of a post are attached to the message, and the files that the agent hands over follow the answer ([ADR-0058](0058-files-of-a-conversation.md)). A post whose file cannot be kept is refused, and one whose file Mattermost does not give waits until it is five minutes old. The files of an answer are posted in one attempt: the bot names what did not get there, and it stays in the conversation.
- `stop` stops what runs in the conversation `mattermost`. Slack ([ADR-0086](0086-slack-direct-messages.md)), Telegram ([ADR-0093](0093-telegram-direct-messages.md)), Discord ([ADR-0097](0097-discord-direct-messages.md)), Teams ([ADR-0099](0099-teams-personal-chat.md)) and WhatsApp ([ADR-0098](0098-whatsapp-direct-messages.md)) are the same bot.
- Text of the model is posted in code blocks, so no link or image in it is fetched.

## Alternatives
- An outgoing webhook or slash command: Mattermost would need a way into the hub and a second secret.
- The websocket: a bridge and reconnect logic for a delay that nobody asked to shorten.

## Consequences
- A reply can take two seconds more. Delivery is at least once: after a crash a result may be posted twice.
- Files are fetched and posted in the pass that polls, so large ones delay the messages of others.
- Several hubs may run. One at a time reads and sends, under a lease of a minute that it renews before each message, so each message is sent by one of them. A hub that stops after a send and before the mark leaves the lease to run out, and the next one sends that message again. A single step longer than the lease can be repeated too.
- A result longer than 16000 characters is cut. A card that long is answered on the web.

## Set up
1. In the System Console allow bot accounts, create a bot and copy its access token. It needs no role beyond posting direct messages, and no team or channel.
2. Set `KUMONREN_MATTERMOST_URL` (https) and `KUMONREN_MATTERMOST_TOKEN`, both or none.
3. With company sign-in, let the client and its people use `offline_access`. Without a refresh token work starts only within 15 minutes of a sign-in or a confirmed page.
4. Each person opens `/app/mattermost`, gets a code and sends it to the bot. Whoever signed in before the bot was set up signs in once more, or follows the link on `/app/background`.
