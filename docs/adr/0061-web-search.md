# ADR-0061: Web search is an MCP server like any other

Status: accepted by the owner 2026-12-25, for [#245](https://github.com/i-Hun/kumonren/issues/245).

## Context
An agent answers from what its model remembers. It has to search the web and read pages, with and without a sandbox. A page is written by strangers: it can tell the model to do things, and its address can lead inside the company. An address that the agent opens can carry out what the agent knows.

## Decision
- **No tool of ours.** Search and reading are two tools of an MCP server in the [catalog](0006-mcp-hub.md). The engine is unchanged, and the calls are in the journal with their query, address and answer.
- **The server is [mcp-searxng](https://github.com/ihor-sokoliuk/mcp-searxng)** (MIT) with [SearXNG](https://github.com/searxng/searxng) (AGPL-3.0, unchanged, a service of its own) behind it. Neither needs a key or money. The operator starts them with `deploy/compose/web.sh on` and names the search engines in `web/searxng.yml`. Whoever has a search service with an MCP server publishes that one instead. Until then the model hears of nothing.
- **Who fetches: Smokescreen, nobody else.** The server and SearXNG are in a network without a way out. The proxy, known from [ADR-0050](0050-sandbox-egress.md), resolves a name, refuses an address that is not public and connects to the one it checked, for each redirect again.
- **The hub limits what goes out**, for any server, with two fields of a tool in the catalog:
  - `opens` names the argument that is an address, or a list of one. Without a person's yes the hub sends the call only for an address that a person wrote in the conversation, that this server showed in it, or that a page it opened links to. Earlier answers of the agent and names of files in a message do not count. The model chooses only `http`, `www` and the last slash, so it cannot write a key into one. An answer to a call that itself brought an address or a link shows nothing, because servers repeat what they are told.
  - `turn_limit` is the number of calls of the tool in one turn: 20 searches and 20 pages here.
- **Size and time:** 5 MB and 20 seconds a page, 10,000 characters at a time, 20 KB an answer. An unreadable page gives the reason as text.
- **A page gives no rights.** It is an answer of a tool. A yes comes only from a person, through the [approval card](0034-approval-card-and-scopes.md).

## What still gets out
- **Queries go to outside search engines.** The tool tells the model to leave out names, keys and private text; nothing checks that. The engines learn a query, the author of a page does not: TinEye, which opens an address in a query, is out. Who cannot accept this publishes another service or sets the tool to `ask`.
- **A choice is a message.** A hostile page with a thousand links learns about ten bits from the one that the model takes, so 20 pages can spell a short key. `turn_limit` caps that, `mode: ask` for pages closes it.
- **A search engine that repeats a query inside of a result** could show a made-up address. A query with an address in it therefore shows nothing. One written another way might pass.

## Alternatives
- **Our own tools in Gleam.** Search, HTML, PDF and address checks to write and keep.
- **Search built into a model.** Few providers, and the hub sees neither query nor pages.
- **Brave, Tavily, Exa and the like as the default.** A key, a price, and one company sees every question. They fit the catalog.
- **The `fetch` server of the MCP project.** It checks no private addresses.
- **A list of allowed hosts.** Useless for search. An operator can set one in `web/hosts.yaml`.
- **Only the checks of mcp-searxng.** One mistake there would open the inside.

## Consequences
- The chart starts them with `webSearch.enabled` ([guide](../guide/web-search.md), also for Exa).
- Search engines may block an address that asks too often. Then the operator names others.
- An operator who publishes another reader has to name its address argument in `opens`, or every address is open.
- `test/scenarios/mcp_hub/web.py` runs the real services against a stand-in for the internet: private and link-local addresses by number, by name and after a redirect, a page that is too large or asks for a key. Not checked: IPv6 behind a name (the proxy asks for IPv4 only), load, quality of the results.
