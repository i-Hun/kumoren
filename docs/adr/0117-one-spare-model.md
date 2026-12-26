# ADR-0117: One spare model for the primary

Status: proposed with its code, 2026-12-26. [#495](https://github.com/i-Hun/kumonren/issues/495).

## Context
A provider can refuse a request after a tool has already done work. Restarting the turn could repeat that work. [ADR-0030](0030-model-endpoints-gateway-no-default.md) already permits fallback when explicitly enabled and shown to the person.

## Decision
- By default there is no spare. The operator can set `KUMONREN_MODEL_SPARE` to the exact model name of one configured additional route. Only the primary can use it. The selection of the conversation does not change.
- Only the hub may switch, once for a request, after the primary exhausts its retries on explicit temporary refusals without output. A lost connection, partial answer, wrong model, denial, stop or possible payment is not permission. LiteLLM rerouting stays off ([ADR-0042](0042-models-through-agentgateway-and-litellm.md)).
- Keep the turn, input and tool results. Check permission, lease, time and limits again. Reserve under a distinct, repeatable request id at the spare's price, send, save and settle as usual. Match the answer against the route asked, including on replay. Never buy a saved answer again.
- Split executors cannot use the spare. Their requests count against the lead's turn ([ADR-0080](0080-split-work-among-executors.md)); replay uses only the requests owned by the turn being replayed.
- When the spare answers, name it for the person from the durable receipt. Keep the checked answer separate from that disclosure for replay and later model requests.

## Alternatives
- **Another key** ([ADR-0096](0096-second-key-and-reasoning-effort.md)) still asks the same model. It cannot cover an unavailable model.
- **Automatic routing in the proxy** could send data to a model the hub did not authorize or reserve for.

## Consequences
Each send counts toward the turn's limits. Earlier holds still count. Even with a spare configured a turn may end without an answer.
