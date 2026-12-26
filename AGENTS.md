# AGENTS.md

Rules for coding agents. Read [docs/CODE.md](docs/CODE.md) before writing code.

## Before you start

- One task is one slice and one pull request.
- Copy the shape of `packages/sessions/src/sessions/accept_message/`. It is the sample slice.
- If the task, an ADR and the code disagree, stop and say so. Do not redesign silently.

## Never

- **No logic of ours outside Gleam.** Packages in Elixir or Erlang are welcome, code of ours in them is not. The one exception is the web UI in TypeScript ([ADR-0036](docs/adr/0036-web-ui-vue-nuxt-pinia.md)): it shows what the hub decides and decides nothing about rights, money or approvals.
- **No `@external` and no `.ex` file** outside `packages/ffi`. A bridge there only starts, calls and converts. It decides nothing and returns typed values.
- **No `let assert`, `assert`, `panic`, `todo`** in `src/`. Return a typed `Result`. No `echo` either.
- **No SQL in Gleam strings.** Write a `.sql` file and run squirrel.
- **No default that hides an error.** Map it to a named variant or return it.
- **No switch that disables a check**, by environment or otherwise.
- **Do not edit** `scripts/code_rules.toml`, `scripts/check_code.py`, `scripts/gleam_rules.py`, `scripts/sql_tables.py`, `.github/` or an applied migration to make a change pass. Ask the owner.

## Always

- Name things by what they do, never by milestone (`i2`, `v0_2`).
- Add a port, table, setting or package only with the code that uses it, in the same pull request. An ADR marked "proposed" is not a task ([ADR-0047](docs/adr/0047-where-we-must-be-better.md)).
- Extend the existing code. Never copy a slice into a new directory.
- Test behaviour through a public function. For a guard or a race, break the code once, see the test fail, and say so in the pull request.
- Take a maintained Hex package when it saves code. Name each new one and the reason in the pull request.
- Keep network calls out of database transactions.
- Commit author is Oleg Nagornyy. Never set an agent identity in git author or committer.
- Change documentation only where a fact in it changed. Every fact has one home; elsewhere link to it.

## Commands

Run them inside the package you changed. Tests of `packages/api_keys`, `packages/approvals`, `packages/audit`, `packages/delegation`, `packages/directory`, `packages/egress`, `packages/erasure`, `packages/files`, `packages/history`, `packages/images`, `packages/instructions`, `packages/jobs`, `packages/mattermost`, `packages/mcp_calls`, `packages/mcp_hub`, `packages/memory`, `packages/models`, `packages/people`, `packages/questions`, `packages/registry`, `packages/rights`, `packages/sessions`, `packages/skill_hub`, `packages/storage`, `packages/tasks`, `packages/triggers`, `packages/usage`, `packages/webhooks` and `packages/wiki` need `DATABASE_URL` and `scripts/migrate.sh`.

```sh
gleam format src test
gleam build --warnings-as-errors
gleam test
gleam run -m squirrel        # after a change in *.sql, packages with SQL only
python3 scripts/check_code.py  # from the repository root
```

In `kumonren-ui/` (Node and pnpm versions in `package.json`):

For `pnpm e2e`, run `deploy/compose/up.sh` first, as `ui-e2e` does. Company sign-in tests need OpenSSL and free port 4461. They reuse the local images in a separate Compose project. With `E2E_BASE_URL` and `E2E_TOKEN` for an existing hub using `e2e/provider.ts`, Playwright excludes those tests because they need a separate hub with its own provider and database.

```sh
pnpm install --frozen-lockfile
pnpm lint && pnpm format:check && pnpm typecheck && pnpm api:check
pnpm test && pnpm build
pnpm api:gen                 # after a change in docs/openapi.json
```

A change is done when CI is green.
