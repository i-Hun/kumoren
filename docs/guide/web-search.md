# Web search

Agents search the web and read pages through an MCP server, so every call is in the journal and obeys the rules of [ADR-0061](../adr/0061-web-search.md). Without the steps here no model hears of the web.

## SearXNG, the default

Needs no key and no money. It is an MCP server, the search engine [SearXNG](https://github.com/searxng/searxng) and a proxy that is their only way out.

On one computer:

```sh
./deploy/compose/web.sh on    # off takes it away again
```

In Kubernetes, add `SEARXNG_SECRET` (a random value) to the Secret, set `webSearch.enabled` and `mcp.enabled`, upgrade, and publish the server. For a release `kumonren`:

```sh
kubectl --namespace kumonren get configmap kumonren-web-search -o 'jsonpath={.data.server\.json}' |
  kubectl --namespace kumonren exec -i deployment/kumonren-hub -c hub -- /app/entrypoint.sh run server publish local company web /dev/stdin
kubectl --namespace kumonren exec deployment/kumonren-hub -c hub -- /app/entrypoint.sh run server on local company web
```

With company sign-in, take an id from `hub people` in place of `local`.

The search engines are `webSearch.engines` in [values.yaml](../../deploy/helm/kumonren/values.yaml), on one computer [searxng.yml](../../deploy/compose/web/searxng.yml). `webSearch.hosts` and [hosts.yaml](../../deploy/compose/web/hosts.yaml) narrow where requests may go. In Kubernetes they go to ports 80 and 443 only.

## Exa

[Exa](https://exa.ai) is a search service of another company, which sees every query and every address that is read. It takes the place of SearXNG under the same name, `web`, and needs none of the three services.

Publish [exa.json](../../deploy/compose/web/exa.json) (in Kubernetes also `.data.exa\.json` of the ConfigMap above), give the key and switch it on:

```sh
hub server publish local company web /dev/stdin < deploy/compose/web/exa.json
hub server key local company web x-api-key /dev/stdin < exa.key
hub server on local company web
```

`hub` is as in [operator.md](operator.md). To go back to SearXNG, run `hub server forget-key local company web` first, or the agent is told that the key of the server cannot be used. Exa also answers without a key, within limits of its own, and refuses some addresses of hosting providers. The agent then reads that the server refused, with the HTTP status.
