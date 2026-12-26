# Architecture

Parts marked *planned* do not exist yet. The [roadmap](ROADMAP.md) says when they come.

```
 Web, chat
       |
 +-----v----------------------------+
 | Hub                              |        PostgreSQL: state
 | sessions, rights, budget, audit  | <----> S3: files
 | boards, Skill Hub, MCP Hub       |
 +--+------------+------------+-----+
    |            |            |
    | start      | turn       | models, tools
    v            v            v
 Launcher      Engine       Gateway ---> providers, MCP servers
 Kubernetes    agent loop
 or Docker       |
    |            v
    +-------> Sandbox: bash, /sandbox
```

## Parts

- **Hub.** The only writer to PostgreSQL. It decides what is allowed and records what happened. One copy runs; a standby comes later.
- **Engine**. Runs the agent loop and keeps nothing important. When a claim expires, another engine takes the turn over. It continues from the records of the hub. Every step is written to the history there before the next one, in the transaction that checks the claim, so an engine that lost the turn writes nothing. A finished step is not repeated: a saved model answer comes back without another provider call, and the charge is recorded once. A tool call that started and has no result is not run again: the model is told that its outcome is unknown. The engine has no database access.
- **Sandbox**. A container for the model's commands. It has no keys and reaches only [listed hosts](adr/0083-sandbox-hosts-per-team.md), none at first. On Docker [OpenShell](adr/0045-openshell-sandbox.md) runs it, on Kubernetes it is [a pod of its own](adr/0046-kubernetes-sandbox-pod-per-agent.md).
- **Launcher**. A small service: start, stop, remove, status, one command. Only it talks to OpenShell, which owns the Docker socket, or creates pods in Kubernetes, and it starts only the approved image.
- **Gateway**. agentgateway is the single exit for calls of MCP servers: it checks the hub token and asks the hub about each. For models it may stand before LiteLLM, which holds provider keys ([ADR-0096](adr/0096-second-key-and-reasoning-effort.md)). Money stays in the hub ([ADR-0042](adr/0042-models-through-agentgateway-and-litellm.md)).

**Stop.** A person may stop a turn before it ends; from then on it can get no answer. The engine learns of it at its next request or renewal, which comes within five seconds, interrupts its model call, summary or tool and confirms. The hub ends a turn without an engine at once, and one with a silent engine when the claim expires. A model request that was already sent is paid at its true price. If a command may still run or the turn started [a background process](adr/0102-background-processes.md), the engine stops the sandbox, waiting up to 30 seconds. Files remain. If the engine dies, the command may run until its timeout (at most ten minutes for bash).

### Shutdown

`KUMONREN_ENGINE_CONCURRENCY` sets workers per replica (Helm `engine.concurrency`). The default is 16; values outside 1–32 prevent startup. On SIGTERM the engine stops claiming, saves the current model step or tool batch and releases the lease. Another engine can resume immediately. All workers share 20 seconds. Unfinished work stays leased until expiry. The engine exits nonzero even after draining; Compose and Kubernetes allow 30 seconds.

Run `gleam export erlang-shipment` in `apps/engine`, then `python3 test/scenarios/turn_workers/run.py` from the root for the [release scenarios](../test/scenarios/turn_workers/run.py), including peak RSS with one and 16 workers under 512 MiB.

## Trust borders

| From | To | Rule |
|---|---|---|
| Person | Hub | [Signed in](#sign-in); every request is checked again on the server |
| Engine | Hub | A short-lived token for one turn; the hub checks each action |
| Model | Tools | A proposal, never a permission |
| Engine | Launcher | A sandbox key and the signed turn token, never the administrator token |
| Launcher | Hub | `LAUNCHER_TOKEN` to [admit and finish sandbox operations](adr/0041-launcher-and-volumes.md#turn-access-and-recovery) |
| Sandbox | Anything | Nothing by default. Listed hosts, narrowed per team, through a proxy |
| Tool result, page, file | Model | Data that may be hostile; it can never widen rights |

Personal fields are removed where data enters the model request, not in the answer. Once a provider has the data, a check of the answer protects nothing.

## Sign-in

Company sign-in uses OIDC ([ADR-0081](adr/0081-one-provider-and-what-it-is-asked.md): `KUMONREN_OIDC_*`, `KUMONREN_GRANT_SECRET`, Helm `hub.signIn`). With `KUMONREN_ADMISSION=approval` newcomers wait for an administrator. SCIM directory: [ADR-0091](adr/0091-company-directory.md). Without a provider the browser takes `KUMONREN_TOKEN`. The browser holds a random secret, the database its digest. Sessions, provider checks and [work without a browser](adr/0022-background-start-check-and-revocation.md#work-without-a-browser-built-2026-12-24): [ADR-0022](adr/0022-background-start-check-and-revocation.md#browser-sessions-built-2026-12-23). People see only their own conversations ([ADR-0054](adr/0054-rights-of-a-person.md)).

## Agent loop

The loop ports the oh-my-pi turn loop ([ADR-0014](adr/0014-kumonren-engine.md#loop-amended-2026-12-22)): short prompt, few tools. With two reports the engine compares them without a sandbox. Without reports the personal agent plans on [its own task board](../packages/tasks/src/tasks.gleam). A launcher URL adds commands, files. A turn begun without a sandbox ends without one. A turn whose reports changed fails. MCP tools: [ADR-0006](adr/0006-mcp-hub.md). Teams have [boards](../apps/hub/src/hub/team_board.gleam) and [split work](adr/0080-split-work-among-executors.md).

1. The hub accepts a message. It opens a turn if idle, steers the running turn or queues the message while stopping.
2. The engine sends the context to the model through the gateway.
3. The model answers or proposes a tool call.
4. Changes of a reply run in order; a failure [stops the rest](adr/0014-kumonren-engine.md#loop-amended-2026-12-22). A command goes to the sandbox, and so do the [base tools](adr/0014-kumonren-engine.md#base-tools-amended-2026-12-22) for files. Any other call goes to the hub, which allows it, refuses it or [asks a person](adr/0079-autonomy.md).
5. The result returns to the context. The hub keeps it in full.
6. The loop ends with an answer, Stop, an empty budget or a wait for a person.

While the model writes, the personal agent's answer comes in parts in the turn's event stream. It is temporary: the stored answer counts ([ADR-0049](adr/0049-reply-text-in-the-event-stream.md)).

**Conversation.** In the [web UI](adr/0036-web-ui-vue-nuxt-pinia.md), send a correction during a turn or ask a follow-up afterwards. Retrying the same request adds no message. The conversation shows whether a correction is pending or read. Read means journaled, not answered. A correction that beats completion keeps the turn open. Stop and failure queue unread corrections in order; the next one starts when the turn ends. Losing a lease lets another engine resume the turn.

**Steering.** A correction never interrupts a running tool. With `KUMONREN_ENGINE_STEER_POLICY=skip` (the default), the engine returns a skipped result for each unstarted call of that reply. With `finish` it runs the remaining batches first. Both put the correction in the next request. Stop, pause and waits for a person still apply. Other settings prevent startup. In Helm: `engine.steerPolicy`.

Approvals: [ADR-0051](adr/0051-held-call-continues-once.md).

**Context.** Each model request carries earlier successful exchanges. An exchange includes the opening question, its read corrections in order and the checked answer. Nothing else from earlier turns enters; full journals stay.

The working copy shortens large tool results. The model can read them in parts or remove, shorten or retell them with `edit_result`. Paid summaries [keep people's words](adr/0014-kumonren-engine.md#conversation); session summaries carry forward. Under `KUMONREN_CONTEXT_TOKENS`, measured content uses the provider's last token density plus 10%; everything else costs one token per byte. If nothing fits, `context_too_large` ends the turn without sending.

**Two profiles.** Required `KUMONREN_MODEL_PROFILE`: `free` for strong models, `guided` for weaker or local ones. It changes no right or limit. The comparison agent keeps prompt and tools; shortening and summaries still follow the profile. Upgrade the hub first. Finish running turns before upgrading or switching.

| | `free` | `guided` |
|---|---|---|
| Personal prompt | from FreeHand | from oh-my-pi |
| Sandbox tools | `bash`, `process` | all six |
| Result tools | `list_results`, `read_result`, `edit_result` | `read_result` |
| Results shortened above | input/4 | input/8 |
| Summaries start above | input | input/2 |

`guided` summarises early only if a full-share summary (input/16) also plans at input/4.

**Images.** `KUMONREN_MODEL_IMAGE_TOKENS`, the tokens of one image, gives `view_image` ([0056](adr/0056-images-of-a-turn-in-postgres.md), [0074](adr/0074-images-leave-with-their-turn.md)).

**Files** go both ways ([0058](adr/0058-files-of-a-conversation.md), [S3](adr/0071-large-bytes-in-s3.md)).

**Programs**: keys ([ADR-0065](adr/0065-keys-for-programs.md)), notifications ([ADR-0067](adr/0067-notifications-for-programs.md)), an MCP server ([ADR-0085](adr/0085-kumonren-as-an-mcp-server.md)).

**Waiting** (*planned*). A turn waiting for a person is saved and its process ends. A new one continues it, rechecking rights and budget ([ADR-0051](adr/0051-held-call-continues-once.md)).

## Money

1. Reserve the maximum price before the request.
2. Mark the reservation as sent.
3. Record the real price after the answer. Cached input has its own price; step 1 assumes none.

Installation, person and team limits, also [daily or monthly](adr/0110-limits-of-a-day-and-a-month.md): each acts. A request counts for the conversation's owner and each of their teams. A sent reservation is never released automatically: an unknown outcome stays until `settle`. Operators use `spend`, `limit`, `limits`, `team`.

## Running on Kubernetes and Docker

The model is [JupyterHub](REFERENCES.md): one hub and a replaceable spawner.

| | Kubernetes | One computer |
|---|---|---|
| Hub, engine, gateway | Deployments | Compose services |
| Sandbox | Pod | Container |
| `/sandbox` of a personal agent | PersistentVolumeClaim | Docker volume |
| Sign-in | Company OIDC | One local user |

Each person has their own sandbox and disk. A session keeps the one of the person who sent its first message; each sandbox runs one turn at a time. While it is busy, a new conversation gets [a sandbox for one turn](adr/0064-conversations-beside-the-busy-disk.md). A turn whose stored sandbox is not the one of its owner gets no key and fails with `no_own_sandbox`.

A sandbox that nobody has used for `SANDBOX_IDLE_SECONDS`, half an hour by default, stops; the disk stays, and the next command starts it again. Team turns get one-time sandboxes, without shared files or secrets. Decision and price: [ADR-0041](adr/0041-launcher-and-volumes.md).

## Data

Each module owns one PostgreSQL schema with the same name, for example `sessions`. Other modules never read its tables. Migrations live in `migrations/` and are never edited after they are applied.
