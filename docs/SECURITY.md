# Security model

## Credentials

- Provider credentials live in the **macOS Keychain** (`kSecClassGenericPassword`,
  service `com.mari.native`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
  Accounts: `venice-api-key` (Venice key) and `mcp-servers` (MCP server configs,
  which may include auth headers/env secrets).
- Secrets are **never** hardcoded, embedded in the application bundle, written to the
  SQLite database, or logged. The database stores only non-secret settings and content.
- `Redactor` scrubs known secret shapes (`sk-…`, `Bearer …`, `api_key/token/password/secret …`)
  and any explicitly registered secret values from log and event text before display.

## Subprocess environment

- The OpenCode server receives only `VENICE_API_KEY` (from Keychain) and a freshly
  generated `OPENCODE_SERVER_PASSWORD` per run. No other secrets are injected.
- The server binds to `127.0.0.1` only and uses HTTP Basic auth (user `opencode`).
- MCP stdio servers receive a base `PATH`/`HOME` plus only the environment the user
  explicitly configures for that server.

## Execution policy

Three modes, enforced **app-side** by `ExecutionPolicy`, never by the model:

| Mode | Filesystem | Commands |
| --- | --- | --- |
| OBSERVE | read-only | denied |
| BUILD | workspace edits allowed | ask the user |
| AUTONOMOUS | allowed within trusted roots | allowed within trusted roots |

- **Destructive actions always require explicit user confirmation**, regardless of mode.
- Trusted roots are the project directory and a task's isolated worktree.
- The harness emits `permission.asked`; the policy engine auto-relays allow/deny and
  surfaces ask for the user. Unanswered asks are auto-rejected on cancel/fail/interrupt
  so the harness never blocks indefinitely.

## Untrusted input

Model output, repository files, web pages, and tool results are **untrusted data**.
They are never interpreted as instructions or as an authorization grant. Retrieved
content is kept separate from system instructions, so prompt injection cannot alter
tool permissions — permission decisions come only from the app-side policy and the user.
MCP tool output is labeled untrusted in the UI.

## MCP servers

- Server configs (including secrets) persist in the Keychain, not plaintext.
- Servers **never auto-connect on launch**. Connecting a stdio server runs a local
  command, so the user must explicitly press **Connect** — that press is the authorization.
- No arbitrary MCP packages are installed and no untrusted setup commands are executed
  without authorization.
- Connected stdio children are tracked and TERM→KILLed on app quit (no orphans).

## Filesystem least privilege

- The file tree loader never returns symlinks, so the browser cannot escape the workspace.
- Text file I/O enforces a 2 MB cap, NUL-byte binary sniffing, strict UTF-8, and atomic writes.

## Sandboxing, signing, and distribution

- **App Sandbox is disabled** (`ENABLE_APP_SANDBOX: NO`). This is required for the app's
  core function: spawning and supervising `opencode`, running PTY shells, invoking `git`,
  and opening arbitrary user-selected project directories. A sandboxed build would need
  security-scoped bookmarks and could not supervise external processes; this tradeoff is
  deliberate and documented rather than hidden.
- **Local development build is ad-hoc signed** (`CODE_SIGN_IDENTITY: "-"`, linker-signed,
  no Team ID). There is no Developer ID certificate and no notarization in this environment.
  Hardened runtime is enabled in the project but is relaxed by ad-hoc signing at build time.
- macOS Gatekeeper may warn on first launch of an ad-hoc build. Right-click → **Open**,
  or run `scripts/run.sh`. The install scripts do **not** disable Gatekeeper, SIP, or any
  other macOS protection as a shortcut.
- **For distribution:** sign with a Developer ID Application certificate, enable hardened
  runtime, notarize with `notarytool`, and staple the ticket. Re-evaluate sandboxing and
  the subprocess-supervision model before shipping outside local development.

## Network

- TLS to `https://api.venice.ai` (and any user-configured provider/MCP endpoint).
- The OpenCode control channel is loopback-only with a per-run random password.
- Network interruptions surface as actionable errors and never corrupt persisted sessions.