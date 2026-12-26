# ADR-0114: The key of a server may stay in the company's secret store

Status: proposed 2026-12-26, together with its code. Needed by [#454](https://github.com/i-Hun/kumonren/issues/454). Builds on [ADR-0006](0006-mcp-hub.md) and [ADR-0063](0063-keys-of-persons.md).

## Context
The keys of MCP servers are encrypted in our database. A company that keeps its keys in Vault does not want a second copy, and changes a key there.

## Decision
- **What:** the shared key of a server, and the secret of our OAuth client. What a person gets at a sign-in stays with the hub, which renews and writes it.
- **Which store:** the key-value engine of version 2 over the HTTP API of HashiCorp Vault, which [OpenBao](https://openbao.org) has too.
- **A place instead of a key:** a path and a field. We seal the place as we seal a key, bound to the server, header and address, so a row changed by hand neither names another secret nor sends one elsewhere. No new table or column.
- **Who names a place:** only whoever runs Kumonren, with a command. The hub reads whatever its token may read, so a place chosen in the web could send any such secret to a server of the chooser's.
- **Every call asks the store.** A changed key is in use at once, and no copy stays, not even in memory between calls.
- **No answer** stops the call before a person is asked about it, and the model hears that the store does not answer. A missing secret or a refused token is said in the log of the hub.
- **Our token** is read from a file at each use. Vault Agent or whoever renews it only writes the file. The hub knows no way to sign in to the store.

## Set up
Give the hub `KUMONREN_VAULT_ADDR` and `KUMONREN_VAULT_TOKEN_FILE`; in Kubernetes `mcp.vault` in [values.yaml](../../deploy/helm/kumonren/values.yaml). The address is `https`; `http` only on the hub's own computer, as for a proxy of Vault Agent. The certificate of a private authority goes into `hub.extraCertificates`.

Let the token read only what Kumonren may send:

```hcl
path "secret/data/kumonren/*" {
  capabilities = ["read"]
}
```

Then, for a published server:

```sh
hub server key-from-store PERSON_ID SCOPE NAME authorization secret/data/kumonren/NAME#key
```

The path is that of the HTTP API, with `data` after the name of the engine. The field holds what the header gets, such as `Bearer …`. The command reads it once, so a wrong place shows at once. `server key` and `server forget-key` replace or drop it.

## Alternatives
- **A short cache:** fewer requests, but a key taken back still goes out for that long.
- **The store's own sign-in (Kubernetes, AppRole):** one for each method, while Vault Agent has them all.
- **All secrets of the hub from the store:** those in the environment are no copy in the database, and an agent or operator of the platform can put them there.

## Consequences
- A call of such a server depends on the store and takes one or two requests to it.
- The hub needs no key in its database for these servers, and a backup holds only the sealed place.
- No namespaces of Vault Enterprise, and no other stores, yet.
