# Comparison with Omnara and OpenClaw Enterprise

Checked on 26 December 2026: [Omnara `8e09e96a`](https://github.com/omnara-ai/omnara/tree/8e09e96a/docs), [OCE `d9740ab`](https://github.com/openclaw/openclaw-enterprise/tree/d9740ab/docs), Kumonren `main` `fbbb850`. Competitor cells come from documentation and source; nothing of theirs was run. For Kumonren `yes` means code on `main`, reachable in an app and tested in CI, not necessarily [tried against the real service](#not-tried-against-real-services). `partial` and `no` are gaps; `none` means no issue yet. Cards are the maintainer's work queue. Read it again at each acceptance.

## Chat and clients

Sources: Omnara [sending-input.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/events/sending-input.mdx), [overview.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/api/overview.mdx), [overview.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/integrations/overview.mdx), [discord.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/integrations/discord.mdx), [mcp-server.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/mcp-server.mdx), [webhooks.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/events/webhooks.mdx); OCE [console.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/console.md), [channels.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/guides/integrations/channels.md), [cli.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/cli.md), [agent-http-chat.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/agent-http-chat.md), [channel drivers](https://github.com/openclaw/openclaw-enterprise/tree/d9740ab/apps/controller/src/drivers/channel). Also Omnara [slack.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/integrations/slack.mdx), [openapi.yaml](https://github.com/omnara-ai/omnara/blob/8e09e96a/api/openapi/openapi.yaml); OCE [agent-sharing.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/console/agent-sharing.md), [gateway-tool-policy.ts](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/apps/controller/src/drivers/compute/gateway-tool-policy.ts), [service-api-keys.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/authentication/service-api-keys.md).

| Capability | Omnara | OCE | Kumonren | Issue, card |
|---|---|---|---|---|
| Web chat with live replies, steps, Stop, approvals | yes | yes (runtime UI) | yes |  |
| Markdown replies | yes | yes | yes |  |
| List, rename and delete conversations | partial | yes | yes |  |
| Files attached and handed back | yes | yes | yes |  |
| Questions to the person with choices | yes | yes | yes |  |
| Voice dictation | no | partial | yes |  |
| Web UI on a phone | partial | partial | yes |  |
| Personal instructions | no | yes | yes |  |
| Cancel or reorder waiting messages | yes | partial | partial | none |
| Reconfigure a running conversation | yes | partial | partial | none |
| Approvals answered in chat | yes | partial | yes |  |
| Mattermost direct messages, Telegram, WhatsApp | no | no | yes |  |
| Slack | yes | yes | yes |  |
| Microsoft Teams | no | yes | yes |  |
| Discord | yes | no | yes |  |
| Command-line client, editors (ACP) | yes | yes | yes; [local snapshots/rollback, @file, @url requests, AGENTS.md, trusted send hooks](guide/local-project.md) | #491 |
| HTTP API (also OpenAI-shaped), event stream, idempotent retries | yes | partial | yes |  |
| Personal and service API keys, request limits | yes | partial | yes |  |
| Kumonren offered as an MCP server | yes | no | yes |  |
| Outbound signed webhooks | yes | no | yes |  |

- Voice messages, spoken answers and images: competitors not compared.
- Omnara cannot rename a conversation. Removing one hides it in Omnara and Kumonren.
- Kumonren's phone tests do not cover the settings pages. Nobody can cancel or reorder a waiting message, and a conversation keeps its first model.
- Chat channels are direct only.

## Agent loop, models, tools

Sources: Omnara [built-in.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/tools/built-in.mdx), [configuration.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/agents/configuration.mdx), [model-providers.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/organization/model-providers.mdx), [prompt_cache.go](https://github.com/omnara-ai/omnara/blob/8e09e96a/internal/model/prompt_cache.go), [mcp.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/tools/mcp.mdx); OCE [configuration.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/configuration.md), [repository-credentials.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/repository-credentials.md), [namespace-plugin-releases.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/namespace-plugin-releases.md). Also Omnara [github.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/integrations/github.mdx), [permissions.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/tools/permissions.mdx); OCE [agent-plugins.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/agent-plugins.md), [connection-templates.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/connection-templates.md), [openclaw-config-schema.json](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/deploy/runtime/openclaw-config-schema.json).

| Capability | Omnara | OCE | Kumonren | Issue, card |
|---|---|---|---|---|
| Durable turns: journal, recovery, Stop, steering | yes | partial | yes |  |
| Context compaction | yes | yes | yes | #397 |
| Provider prompt cache | yes | partial | yes |  |
| Several models, personal choice | yes | yes | yes |  |
| Provider formats, key failover, reasoning effort | yes | partial | yes |  |
| Web search and page reading | yes | partial | yes |  |
| Shell and files in a sandbox | yes | yes | yes |  |
| Background processes | yes | yes | yes |  |
| Wake on a background command's end or output | yes | partial | yes |  |
| Tool definitions loaded on demand | yes | yes | yes | #293 t_43223d61 |
| Many tool calls from a script with one approval | partial | partial | yes |  |
| Remote MCP servers with access control | yes | yes | yes |  |
| MCP call in the person's own name | no | partial | yes |  |
| MCP sign-in by OAuth with discovery and renewal | partial | partial | yes |  |
| Approval rules per tool, with named or automatic approvers | partial | yes | partial | none |
| Work with code in GitLab | no | no | yes |  |
| Work with code on GitHub | yes | yes | yes |  |
| A pull request event starts a review | yes | no | yes |  |

- Kumonren sizes sent history by provider tokens.
- OCE's script calls and tools on demand come from the bundled runtime; its MCP calls use the agent's account.
- Kumonren: no named approvers.

## Agents, teams, work

Sources: Omnara [overview.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/agents/overview.mdx), [multi-agent.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/agents/multi-agent.mdx), [skills.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/tools/skills.mdx); OCE [agents.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/agents.md), [agent-automations.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/agent-automations.md), [presets.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/presets.md), [gateway-tool-policy.ts](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/apps/controller/src/drivers/compute/gateway-tool-policy.ts).

| Capability | Omnara | OCE | Kumonren | Issue, card |
|---|---|---|---|---|
| Agents written by teams, versioned | yes | yes | yes |  |
| Agents picked and edited in the web | yes | yes | yes |  |
| Ready agent templates | yes | yes | yes |  |
| Subagents and delegation | yes | yes | yes |  |
| One agent asks another | yes | partial | no | #310 t_38aab493 |
| Share an agent with chosen people | partial | yes | partial | none |
| Team board with human acceptance | no | no | yes |  |
| Goal work with an independent check | no | partial | yes | #396 |
| Schedules, webhooks and wake-ups | yes | partial | yes | #135 t_d489326e |
| Skills with versions, review, sharing | partial | partial | yes |  |
| Skill and plugin package import | partial | yes | yes |  |
| Agent suggests a skill after work | no | partial | yes |  |
| Memory the agent reads and writes, with search | yes | partial | yes |  |
| Memory screen | yes | partial | yes |  |
| Import from another platform | partial | partial | partial |  |

- Kumonren shares agents with teams, not chosen people. At the default autonomy level an agent's card ends without review. The goal judge sees only the result text. Memory search needs an engine. Import takes its JSON and Hermes. Suggestions: web-only.

## Sandbox, machines, keys

Sources: Omnara [overview.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/machines/overview.mdx), [pools.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/machines/pools.mdx), [secrets.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/organization/secrets.mdx), [configuration.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/self-hosting/configuration.mdx); OCE [compute-matrix.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/drivers/compute-matrix.md), [sandbox-policies.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/sandbox-policies.md), [credential-sources.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/credential-sources.md). Also Omnara [docker-machines.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/self-hosting/docker-machines.mdx); OCE [selection.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/drivers/selection.md), [agent-sandbox-policy.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/guides/topics/agent-sandbox-policy.md), [vault.ts](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/apps/controller/src/drivers/secret/vault.ts).

| Capability | Omnara | OCE | Kumonren | Issue, card |
|---|---|---|---|---|
| Sandbox on Docker and Kubernetes, lasting disk | partial | partial | yes |  |
| Image and size per agent | yes | partial | no | #287 t_a0843ce5 |
| Egress rules per team and agent | partial | yes | yes |  |
| Allow a refused host from the web | no | yes | yes | Administrators, existing lists only |
| Allowed API from the sandbox with an injected key | partial | yes | no | #289 t_542f9f07 |
| A person's own machine | yes | partial | no | #290 t_0c708840 |
| Keys encrypted at rest | yes | yes | yes |  |
| External secret store | no | yes | partial | #454 |
| Rotation of the sealing secret | partial | partial | yes |  |

- Omnara's Docker pools are for demos and it has no Kubernetes provider, but it offers [cloud sandboxes](#not-taken). OCE's Compose driver rejects new agents' authentication.
- Omnara can rewrap secrets only in code that no command calls.

## Company control and operation

Sources: Omnara [members.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/organization/members.mdx), [budgets.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/organization/budgets.mdx), [traces.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/events/traces.mdx), [deployment.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/self-hosting/deployment.mdx); OCE [authorization.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/authorization.md), [scim-users.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/guides/deploy/scim-users.md), [audit-log.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/guides/topics/audit-log.md), [metrics.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/reference/metrics.md), [deployments.yaml](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/deploy/helm/openclaw-enterprise/templates/deployments.yaml). Also Omnara [costs.mdx](https://github.com/omnara-ai/omnara/blob/8e09e96a/docs/organization/costs.mdx); OCE [agent-logs.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/guides/topics/agent-logs.md), [audit-export.md](https://github.com/openclaw/openclaw-enterprise/blob/d9740ab/docs/guides/topics/audit-export.md).

| Capability | Omnara | OCE | Kumonren | Issue, card |
|---|---|---|---|---|
| Company sign-in (OIDC), revocation | yes | yes | yes |  |
| Who may enter, admin page | yes | yes | yes |  |
| Directory provisioning (SCIM, groups) | no | yes | yes |  |
| Teams and roles | yes | yes | yes |  |
| Spend limits per person and team | partial | no | yes |  |
| Spend and limits in web and API | yes | partial | yes |  |
| Cost estimates and usage over time | yes | partial | yes |  |
| Audit log read and export | no | yes | yes |  |
| Audit of agent actions | partial | partial | yes |  |
| Agent runtime logs and diagnostics in the web | partial | yes | partial | Recent sandbox events and configuration, not process output |
| MCP servers managed in the web | yes | yes | yes |  |
| Metrics, readiness, alerts | yes | partial | yes |  |
| Traces over OTLP | yes | yes | yes |  |
| Deletion of data and retention | partial | partial | no | #308 t_e8da3166 |
| Backup with a tested restore | no | no | yes |  |
| Compose and Helm install, upgrade, private CA | partial | partial | yes |  |
| Several hub replicas and failover | yes | no | no | #74, #129 t_f03a18a2, t_ac2c14c7 |
| Background maintenance | yes | partial | yes |  |
| Measured load of a large company | no | no | no | #217 t_bc079ba4 |
| User and operator guide | yes | yes | yes |  |

- Omnara budgets reset daily to monthly but are not per person. Kumonren's installation budget never resets.

## ADR-0047 rows

All eight hold; row 6 for MCP results only.

## Not tried against real services

- Slack, Teams, Telegram, Discord, WhatsApp (Meta restricts AI assistants: read its terms first).
- github.com with its sign-in; GitLab, Airflow, Jira, Confluence outside CI.
- Entra ID, Okta, Google: sign-in and SCIM.
- Model key failover, voice and images, trace collector, large import.
- Templates and schedules with a real model; Claude Code or Codex as MCP clients.

## Other open work towards the goal

Load (#217), a refused long prompt (#397), repeated tool calls (#398), heavy jobs (#343), Bazel (#347). Pilot #73 (t_5222e3d3) is a separate step.

## Not taken

Change a line here by a decision of the owner, then open an issue.

- Hosted cloud, managed models, prepaid credits, vendor-run deployments: Kumonren is self-hosted.
- Many tenants in one installation and custom roles: one installation serves one company.
- Passwords, social sign-in and SAML: the company provider signs people in.
- Cloud sandbox providers and machine pools, Windows hosts: two drivers and a connected machine (#290) cover the need.
- Other consumer messengers: the matrix lists the chat channels.
- Client-side custom tools and a TypeScript SDK: an application offers tools as an MCP server and uses the OpenAPI file.
- Browser and computer use: outside both products' default set.
- Product theming and an in-app assistant that clicks the interface.
- Backlog #75 offline install, #76 heavy compute, #77 knowledge layer, #78 experiment log, #131 conversation branches, #132 advisor model: neither product has them as a feature that Kumonren lacks, so the goal does not need them.
