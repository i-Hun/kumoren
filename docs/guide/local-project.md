# Work with a local project

Run from `apps/cli` on your own Linux machine. Give the absolute path of a small project you own, without a trailing slash, `.` or `..` components, links or a mount inside it. Use a private, writable parent directory on the same filesystem. Stop other writers (including builds) first. These commands check paths, not concurrent changes by another process. Never run the CLI from an untrusted checkout of Kumonren itself.

```sh
project="$HOME/src/orders"
id=$(gleam run -- snapshot "$project") || exit 1
printf 'Snapshot: %s\n' "$id"
# Sign in first (gleam run -- help), then ask for a review:
gleam run -- send --project "$project" review -- 'Compare @file:src/orders.gleam with @url:https://example.org/orders'
# After making local edits, to undo them:
gleam run -- rollback "$project" "$id"
```

## What rollback does

Snapshot and rollback are offline. They neither invoke Git nor change the root `.git` directory or file. The CLI saves **all other files**, including ignored files and secrets, beside the project in `PROJECT.kumonren-ID`. Keep the printed ID: it checks the project path, names, contents and ordinary permissions. An identical snapshot reuses its copy. A missing or changed copy won't restore.

Rollback checks both trees and stages the replacement first. It moves the current entries, including additions, to `PROJECT.recovery-…` and installs the snapshot. It prints the recovery location. This is **not atomic**: if interrupted, check both the project and the recovery directory for your latest work before doing anything else. The original snapshot remains. Remove obsolete copies and any leftover `.restore-…` staging directory yourself after checking them.

Limits per tree: 4,096 files and directories, 32 directory levels, 8 MiB per file and 32 MiB total. Use regular, singly linked files and directories with UTF-8 names. A non-UTF-8 name anywhere in the scanned project or snapshot stops the operation before saving or moving files. No nested `.git`, special files or backslashes. Only contents and ordinary permission bits are restored, not owners, dates, ACLs or extended attributes.

## What leaves your computer

Only `send --project` expands references. Review **both** the project root's `AGENTS.md` (included whenever present) and the files you name before sending. They become part of the message visible to the hub and model, not personal instructions or permission to open URLs. No directory is mounted, and the agent cannot apply its changes to your checkout. Ordinary `send`, replies, remote messages and text inside files trigger no local reads.

- Separate references with whitespace, up to eight. `@file:path` takes a project-relative path without spaces, up to 1,024 bytes and 32 components. Files including `AGENTS.md` must be UTF-8 without NUL and at most 8,192 bytes each. A missing explicit file, unsafe path or oversized message (32,000 bytes after expansion) stops the send.
- `@url:https://…` requests only the configured, approved [web MCP reader](web-search.md): `web/web_url_read` with `url` or Exa's `web/web_fetch_exa` with `urls` containing just that address. Use a dotted hostname, no credentials or port, up to 2,048 bytes. The CLI never fetches it. The request tells the model to treat the page as untrusted data and report an unavailable or refused reader without trying a fallback or direct HTTP. The model may not call the tool; the hub's permissions and approvals still apply.

## Optional send hook

Set `KUMONREN_SEND_HOOK` yourself in a trusted shell, for example to `"$HOME/.local/bin/review-notify"`. Never source project settings. This must be an absolute path to a trusted executable outside the project, without links. Neither it nor its directory may be group- or world-writable. It runs with **your account**, not in a sandbox. Use a quiet, self-contained program that runs no project code. It starts in `/` with only a system PATH, no message or token, and one argument:

- `before-send` after preparing the message. Failure prevents submission.
- `after-send` after the hub acknowledges it, before waiting for a reply. Failure exits 1 but **does not undo submission**. Use `follow`, not `send`.

Only project sends run these hooks. They require `/usr/bin/env` and GNU `/usr/bin/timeout` (five seconds, then one second to exit). They run once per invocation, not per transport retry. A manual repeat with `--idempotency-key` runs hooks again and needs the same expanded text. Unset the variable to stop using the hook.
