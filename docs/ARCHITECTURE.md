# Architecture

Mari Native splits into a SwiftUI application target (`App/`) and a Swift 6
library (`Packages/MariCore`) that holds all non-UI logic. The library is
actor-confined and unit-testable without a UI; the app layer is `@MainActor`
`@Observable` stores that mirror core state and drive views.

## Component map

```
┌──────────────────── MariNative.app (SwiftUI, @MainActor) ────────────────────┐
│ RootView: sidebar │ center pane (chat/agent/team/editor) │ inspector │ terminal │
│ Stores: AppState · HarnessStore · OrchestrationStore · MCPStore · SkillStore    │
│         TerminalStore · FileBrowserStore · FileEditorStore · LocalModelStore    │
│         ModelLibraryStore                                                       │
│ Views:  ChatView · AgentView · OrchestrationView · MCPView · SettingsView       │
│         FileBrowserView · FileEditorView · TerminalPaneView · Theme             │
│         LocalModelsView · ModelLibraryView · SkillsPane · ParameterEditor       │
└───────────────┬─────────────────────────────────────────────────────────────────┘
                │ AsyncStream events, await calls
┌───────────────▼──────────────────── MariCore (SPM) ───────────────────────────┐
│ Venice        OpenAI-compatible client: SSE streaming, tools, retry, usage/cost  │
│ Providers     LLMProvider protocol → Venice / OpenRouter / Ollama adapters       │
│ Harness       OpenCodeSupervisor (process) + OpenCodeClient (HTTP/SSE) + policy  │
│ Skills        AgentSkill + BuiltInSkills (uncensored instruction blocks)         │
│ Orchestration AgentRole · AgentTask · WorktreeManager · Orchestrator actor       │
│ Persistence   Database (SQLite actor) + PersistenceStore (Codable snapshots)     │
│ Security      KeychainStore · Redactor                                           │
│ MCP           MCPTypes · MCPTransport (stdio/HTTP) · MCPClient actor             │
│ LocalModels   Scanner (disk) · RuntimeLocator · LocalModelServer actor ·         │
│               ModelCatalog (HF Hub + RunSpeed) · ModelDownloader actor (hf CLI) ·  │
│               GenerationParameters / ParameterCatalog (per-provider dialects)    │
│ Files         FileTreeLoader · TextFile      Terminal  ZshIntegration · ProcGroup│
└───────────────┬─────────────────────────────────────────────────────────────────┘
                │ spawn + HTTP Basic auth + SSE
         opencode serve (v2, owned subprocess, per-project directory)
                │ provider=venice (built-in), VENICE_API_KEY injected from Keychain
         https://api.venice.ai/api/v1
```

## Key flows

**Chat (direct Venice).** Composer → `ChatSession.send` → `VeniceClient.streamChat`
→ SSE deltas appended to a streaming `DisplayMessage`; `usage` and `cost` read from
the response. Sessions persist on every update.

**Coding agent.** `HarnessStore.startServer` launches the supervisor, which spawns
`opencode serve --port N --hostname 127.0.0.1` with a generated
`OPENCODE_SERVER_PASSWORD` (HTTP Basic, user `opencode`). `newSession` →
`OpenCodeClient.createSession(location, model, permissions)`; `prompt` starts the
async agent loop; the `/api/event` SSE stream drives the session timeline, tool
calls, and diffs. `permission.asked` events are evaluated by `ExecutionPolicy`:
allow/deny are auto-relayed, ask is surfaced for the user. `compact` requests
context compaction at the next step boundary. On every send, `HarnessStore.syncSkills`
injects each enabled `AgentSkill` as a named session instruction entry (and removes
entries for skills turned off), so the built-in uncensored skills and any custom
skills genuinely shape the model's context for both Venice and local providers.
`session.reasoning.delta` events accumulate into a per-message thought process that
renders as a collapsible "Thinking" block and persists with the transcript. Skills
shape output only; `ExecutionPolicy` still gates every destructive action.

**Multi-agent team.** `OrchestrationStore` mirrors the `Orchestrator` actor.
`submit` enqueues an `AgentTask` (role, prompt, `dependsOn`). The scheduler runs
ready tasks with bounded parallelism (`maxConcurrent = 2`), injecting prerequisite
`resultSummary` as handoff context. Builder/tester tasks run in isolated git
worktrees (`WorktreeManager`); when isolation is impossible (non-git directory) it
serializes access to the shared workspace. A permission gate inside the orchestrator
relays per-role policy decisions so tasks never stall on unanswered asks. Cancel →
interrupt; retry re-runs; failure cascades to queued dependents. Every transition is
persisted; restore fails stale running tasks.

**Terminal.** `TerminalStore` hosts SwiftTerm `LocalProcessTerminalView` (real PTY
zsh) per tab. `ZshIntegration` installs a private `ZDOTDIR` wrapper that sources the
user's real rc files and adds an OSC 7 cwd hook. Closing a tab kills the whole
process group (`ProcessGroup`, TERM→KILL), not just the shell.

**MCP.** `MCPStore.connect` builds a `StdioMCPTransport` (spawns a local command) or
`HTTPMCPTransport` (single endpoint, session-id echo, SSE responses), wraps it in an
`MCPClient`, performs the `initialize` → `notifications/initialized` handshake
(protocol `2025-06-18`), then `tools/list`. `callTool` returns content blocks; output
is treated as untrusted. Servers never auto-connect on launch.

## Process supervision

The app owns every subprocess it starts. The supervisor auto-restarts an unexpectedly
exited server (max 3, backoff 1/2/4 s; budget resets only on manual start) and rebinds
the client/state stream to the new port. On quit, nonisolated `emergencyStop()`
synchronously TERM→KILLs the server, terminal process groups, and MCP stdio children
via `Mutex`-guarded PIDs — async cleanup would not run before exit.

Local models follow the same rule. `LocalModelServer` runs at most one model: a GGUF file
through `llama-server`, an MLX folder through `mlx_lm.server`, or an Ollama model through
the Ollama daemon (started here only when it is not already running). Each listens on
127.0.0.1 and speaks the OpenAI chat API, so Chat reuses `VeniceClient` with a different
base URL. Loading replaces the previous model; unloading and quitting stop the process.
Agent sessions retain their OpenCode session ID when the active model changes. Mari registers
the active loopback model as an OpenCode provider and switches the existing session before
sending the next prompt. OpenCode owns live context and compaction. Mari stores the visible
transcript and tool timeline, and saved conversations can be attached as reference material.

**Model catalog (download).** `ModelLibraryStore` drives the Catalog settings pane. By default it
shows a curated feed of only abliterated / uncensored / Heretic models: `ModelCatalog.fetchUncensored`
merges parallel `mlx-community` searches for those keywords, dedupes, and keeps rows whose name or
tags match `uncensoredKeywords` (a toggle lists all MLX models). `ModelCatalog` reads `usedStorage`
per model for an accurate size; a reported size of 0 is treated as unknown. `CatalogModel.runSpeed`
badges each row Fast / Average / Slow / Won't-fit for the current Mac, taking the slower of memory
pressure (weights vs unified memory) and absolute weight size, estimating size from the name
(`ModelNameParser.parameterCount` × quantization bytes) until the exact size loads.
`ModelDownloader` (actor) shells out to the `hf` CLI
(`hf download <repo> --max-workers 4`), parsing tqdm stderr into file-count progress, and
deletes with `hf cache rm model/<repo> --yes`. Downloads land in the standard HF cache
(`~/.cache/huggingface/hub`), so a finished model is picked up by the existing
`LocalModelScanner` and appears under "On this Mac" — no second copy, and it loads through
the same `LocalModelServer`. One download runs at a time; cancel and quit call nonisolated
`emergencyStop()`. The `hf` runtime is located on PATH; if absent the pane explains how to
install it rather than failing silently.

## Persistence

SQLite at `~/Library/Application Support/MariNative/mari.sqlite`, WAL mode,
`foreign_keys ON`, `PRAGMA user_version` migrations applied in transactions inside a
`Database` actor. `PersistenceStore` exposes `Sendable` `Codable` snapshots.

| Version | Tables |
| --- | --- |
| 1 | `chat_sessions`, `chat_messages`, `agent_sessions`, `agent_messages`, `settings` |
| 2 | `agent_tasks` |

Session export/import is JSON (`formatVersion: 1`). Import always assigns a fresh
UUID and never overwrites an existing session.

## Testing

- `swift test` in `Packages/MariCore`: SSE parser, retry, redaction, execution
  policy, harness client/supervisor, process group, zsh integration, file I/O,
  persistence/migrations, orchestration state machine, worktrees, MCP framing +
  live stdio/HTTP subprocess tests, provider mapping.
- Live Venice inference tests are gated behind `MARI_INTEGRATION=1` +
  `VENICE_API_KEY`; they are skipped (and reported as skipped) otherwise.
- `Packages/TerminalSmoke`: PTY echo, resize, OSC 7 cwd, process-group cleanup.
- App: `xcodebuild build` + launch smoke; UI golden paths driven on the built app.
