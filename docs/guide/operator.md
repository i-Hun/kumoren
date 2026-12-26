# Run Kumonren

## Commands and settings

The commands of this page run in the hub. For short, `hub` below is:

```sh
# one computer
hub() { docker compose --project-directory deploy/compose exec -T hub /app/entrypoint.sh run "$@"; }
# Kubernetes
hub() { kubectl --namespace kumonren exec -i deploy/kumonren-hub -c hub -- /app/entrypoint.sh run "$@"; }
```

A command that does not exist prints the list of those that do.

Settings are in two places. Each is explained in [values.yaml](../../deploy/helm/kumonren/values.yaml).

| | One computer | Kubernetes |
|---|---|---|
| Where | `deploy/compose/.env` | the Secret `kumonren` (`kumonren.env`) and the values of the chart (`kumonren.yaml`) |
| Apply | `./deploy/compose/up.sh` | `helm upgrade` as [installed](install.md#in-kubernetes); after a change of the Secret also `kubectl --namespace kumonren rollout restart deployment/kumonren-hub` |

## Sign-in

Without company sign-in there is one local user, and whoever has `KUMONREN_TOKEN` is that user. For a company:

1. At your OpenID Connect provider register a confidential client with the redirect address `https://HOST/auth/callback`.
2. Set the values below and apply them.
3. Sign in first with the account that you named as the first administrator.

| `.env` | Chart | |
|---|---|---|
| `KUMONREN_OIDC_ISSUER` | `hub.signIn.issuer` | the issuer of the provider |
| `KUMONREN_OIDC_CLIENT_ID` | `hub.signIn.clientId` | |
| `KUMONREN_OIDC_CLIENT_SECRET` | the same name in the Secret | |
| `KUMONREN_PUBLIC_URL` | `hub.signIn.publicUrl` | `https://HOST`, without a path |
| `KUMONREN_GRANT_SECRET` | the same name in the Secret | 32 random bytes or more (`openssl rand -hex 32`) |
| `KUMONREN_FIRST_ADMINISTRATOR` | `hub.signIn.firstAdministrator` | your subject (claim `sub`) at the provider |
| `KUMONREN_ADMISSION` | `hub.signIn.admission` | `everybody` whom the provider knows, or `approval` |

Settings for Keycloak, Entra ID, Okta, Google, GitLab and Dex, and what to do with Active Directory or SAML, are in [ADR-0081](../adr/0081-one-provider-and-what-it-is-asked.md#settings-by-provider).

## People and teams

An administrator lets people in and shuts them out on `/app/people`, and makes teams on `/app/teams`. The same with commands:

```sh
hub people                          # ids, names and state
hub enable PERSON_ID                # lets in a person who waits or was shut out
hub disable PERSON_ID               # shuts out and ends their roles
hub erase PERSON_ID                 # deletes their content for good
hub administrator PERSON_ID         # the first administrator, while there is none
hub team ADMIN_ID TEAM PERSON_ID    # makes the team if needed and adds the person
hub audit                           # the action log
```

## Models

The hub calls an OpenAI-compatible endpoint. A new installation on one computer points at a stand-in. Set the real one:

| Setting | |
|---|---|
| `KUMONREN_MODEL_URL`, `KUMONREN_MODEL_KEY` | the endpoint, as the hub reaches it, and its key |
| `KUMONREN_MODEL` | the name of the model |
| `KUMONREN_MODEL_PROFILE` | `free` for a strong model, `guided` for a weaker or local one |
| `KUMONREN_CONTEXT_TOKENS`, `KUMONREN_MAX_OUTPUT_TOKENS` | its context and its longest answer |
| `KUMONREN_INPUT_PRICE`, `KUMONREN_OUTPUT_PRICE` | microdollars per million tokens |
| `KUMONREN_PRICE_VERSION` | a name for these prices; give it a new one when they change |
| `KUMONREN_MODEL_IMAGE_TOKENS` | set it if the model takes images |
| `KUMONREN_REASONING_EFFORT` | how hard it thinks, such as `low`; optional |

Other formats and several keys of one model: [models.yaml](../../deploy/compose/models.yaml), Helm `modelGateway`.

Several models, the prompt cache and timeouts: [values.yaml](../../deploy/helm/kumonren/values.yaml).
Media: `KUMONREN_TRANSCRIPTION_*` ([ADR-0090](../adr/0090-dictation.md)), `KUMONREN_SPEECH_*` ([ADR-0110](../adr/0110-voice-messages-and-spoken-answers.md)), `KUMONREN_IMAGE_GENERATION_*` ([ADR-0109](../adr/0109-images-that-an-agent-makes.md)).

## Tools of MCP servers

Agents get tools from published MCP servers. On one computer the gateway runs already; in Kubernetes set `mcp.enabled`.

Company servers are managed on **Tool servers** (`/app/mcp-servers`, [ADR-0107](../adr/0107-mcp-servers-in-the-web.md)), or with a shell:

```sh
hub server read https://mcp.example/mcp > server.json   # its tools, as the server names them
# Remove from server.json what agents must not have.
hub server publish PERSON_ID SCOPE NAME /dev/stdin < server.json
hub server on PERSON_ID SCOPE NAME
hub server list
```

- `PERSON_ID`: `local` without company sign-in, else an id from `hub people`. `SCOPE`: `company`, `team/NAME` or `personal/PERSON_ID`.
- One key for everybody: `hub server key PERSON_ID SCOPE NAME HEADER /dev/stdin`, or [Vault](../adr/0114-keys-from-a-secret-store.md#set-up). Reading a server with a key: `hub server read URL HEADER FILE`.
- Each person with their own account: found from the address ([ADR-0108](../adr/0108-sign-in-found-from-the-address.md)), or [ADR-0063](../adr/0063-keys-of-persons.md) and [ADR-0075](../adr/0075-one-sign-in-connects-every-account.md). GitHub: [ADR-0088](../adr/0088-servers-as-they-are.md). Airflow: `mcp.airflow` in [values.yaml](../../deploy/helm/kumonren/values.yaml).
- A server with a private authority's certificate cannot be called.
- [Web search](web-search.md): SearXNG or Exa ([ADR-0061](../adr/0061-web-search.md)).

**What agents ask before they do.** By default nothing: they change, send and delete without asking. `KUMONREN_AUTONOMY` (`hub.autonomy`) set to `reversible` or `read` makes them ask ([ADR-0079](../adr/0079-autonomy.md)). Think about it for an agent that reads what strangers write.

## Chat, memory and programs

- A bot in [Mattermost](../adr/0055-mattermost-direct-messages.md#set-up), [Slack](../adr/0086-slack-direct-messages.md#set-up), [Telegram](../adr/0093-telegram-direct-messages.md#set-up), [Discord](../adr/0097-discord-direct-messages.md#set-up), [Microsoft Teams](../adr/0099-teams-personal-chat.md#set-up) or [WhatsApp](../adr/0098-whatsapp-direct-messages.md#set-up), one of them.
- Memory needs a search engine. Without one agents remember nothing. On one computer see [memory.yaml](../../deploy/compose/memory.yaml); in Kubernetes put the settings `KUMONREN_HINDSIGHT_*` or `KUMONREN_MEMORY_ENGINE` in the Secret and run the servers yourself.
- Programs ask agents with [keys](../adr/0065-keys-for-programs.md); Kumonren is also an [MCP server](../adr/0085-kumonren-as-an-mcp-server.md).

## Commands and files of agents

A sandbox reaches no network. Open hosts for all sandboxes with `SANDBOX_HOSTS` (`.env`) or `launcher.hosts` (chart) ([ADR-0050](../adr/0050-sandbox-egress.md)). What was refused:

```sh
docker compose --project-directory deploy/compose logs launcher    # one computer
kubectl --namespace kumonren logs deployment/kumonren-egress          # Kubernetes
```

## Limits and spend

Amounts are microdollars: 1000000 is one dollar. Limits can reset [daily, monthly](../adr/0116-limits-of-a-day-and-a-month.md) (UTC); **installation budgets never.**

| Setting | Limits |
|---|---|
| `KUMONREN_BUDGET_MICRO` | what the whole installation may spend |
| `KUMONREN_TURN_LIMIT_MICRO` | the cost of one turn |
| `KUMONREN_TURN_REQUEST_LIMIT` | the model requests of one turn |

The page **Spend** shows spend and changes limits ([who may](../adr/0105-who-sees-spend.md)). So does `hub`:

```sh
hub spend                            # by person, team, key and model
hub spend turns
hub limit person PERSON_ID 5000000   # never resets; `none` removes
hub limit team TEAM 20000000 month   # or `day`
hub limits
```

A request whose outcome is unknown stays counted at its maximum. `hub spend` lists it; when the provider tells you the real numbers, record them with `hub settle REQUEST_ID MODEL INPUT_TOKENS OUTPUT_TOKENS COST_MICRO`.

## Backup

Set up [backup and restore](../BACKUP.md) before people use the installation, and rehearse a restore. Keep `deploy/compose/.env`, or `kumonren.env` and `kumonren.yaml`, apart from the backup: it does not hold your secrets.

## Upgrade

1. Make a [backup](../BACKUP.md#make-one).
2. Get the new code: `git pull`.
3. One computer: `./deploy/compose/up.sh`.
4. Kubernetes: set a new `TAG`, [build and push](install.md#in-kubernetes) the images, put them in `kumonren.yaml`, then run the `helm template` and `helm upgrade` commands again. Keep the Secret. A new sandbox cannot start between these two commands.

The database migrates by itself. An installation from before the setting of [autonomy](../adr/0079-autonomy.md) asks nobody after the upgrade: to keep the questions, set `read` before it.

## Troubleshooting

Logs: `docker compose --project-directory deploy/compose logs hub` (or `engine`, `launcher`), and `kubectl --namespace kumonren logs deployment/kumonren-hub -c hub`.

| What you see | What to do |
|---|---|
| `hub did not start: NAME is not set`, `has an invalid value` or `is too low` | Correct that setting and apply. |
| `helm upgrade` fails and the old hub goes on | A migration failed: `kubectl --namespace kumonren logs job/kumonren-migrate`. |
| `model_unavailable`, or answers never come | Check the URL, the key and the name of the model, and that the hub reaches the URL. |
| `budget_exhausted` | Raise `KUMONREN_BUDGET_MICRO`. |
| `person_limit_reached`, `team_limit_reached` | `hub limits`, then raise or remove the limit. |
| `turn_limit_reached`, `turn_request_limit_reached` | One turn was too expensive or too long: raise the turn setting, or give the agent a smaller task. |
| Files answer `try_again` | The S3 server is away. |
| `no_sandbox` for a file | Sandboxes are off: `launcher.enabled`. |
| Tools are gone after a restore | Every server is off: check it, then `hub server on`. People connect their accounts again. |
