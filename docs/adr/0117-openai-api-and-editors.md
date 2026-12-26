# ADR-0117: An API of the OpenAI shape, and editors over ACP

Status: proposed 2026-12-26, together with its code.

## Context
Much software already talks to a model through the chat completions API of OpenAI, and code editors talk to agents through the Agent Client Protocol (ACP). Neither can use the public API of the hub as it is.

## Decision
1. **The hub serves `GET /v1/models` and `POST /v1/chat/completions`,** with and without a stream. A client takes `<hub>/v1` as its base URL and a key for programs ([ADR-0065](0065-keys-for-programs.md)) or the local token as its API key. It is not under `/api/v1`: its shape is not ours.
2. **A request is a message in a conversation.** It runs the agent, with its tools, rights and limits, not a bare model. The models are those a person may choose.
3. **Without `x-kumonren-conversation` each request opens a new conversation,** because such a client sends its whole history each time. The history goes in as one message; what exceeds 32 000 characters is left out, the oldest first, and the message says so. With the header the conversation goes on and gets the instructions and the last message. The answer names the conversation in the same header.
4. **The same `idempotency-key` names the same conversation and message,** so a repeat starts no second turn.
5. **What a program cannot do ends the answer.** When the agent waits for an approval or an answer, the reply says so and names the conversation; the person answers in Kumonren. Tools of the client, pictures and `n` above 1 are refused. No token counts are given.
6. **`kumonren acp` is the agent of an editor:** the client of [ADR-0089](0089-client-for-a-terminal.md) speaks ACP version 1 on standard input and output, over the public API, with the sign-in of the person. A session is a conversation. A card becomes `session/request_permission`, with "once" only; a question ends the prompt, and the next one answers it.
7. **The agent works in its sandbox, not in the folder of the editor.** It sees what the editor puts into a prompt: text, sent files and links. The working directory and the MCP servers that the editor names are not used.

## Alternatives
- **One conversation for each key:** two clients with one key would mix their histories.
- **Finding the conversation by comparing histories:** a client edits and cuts its history, and a wrong match shows one history to another request.
- **Offering the files and the terminal of the editor to the agent:** needs tools that run on the computer of the person through the hub. The connected machine (#290) is the place for that.
- **A library for ACP:** the Elixir ones are young, and we would still bridge them; the few messages used are written in Gleam.

## Consequences
- A client that sends its history gets a conversation per request in the list of the key's owner.
- A request without a stream waits at most ten minutes; a turn goes on when its reader has left.
- An editor cannot load an earlier session.
