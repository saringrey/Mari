# Mari Native

A fully native macOS autonomous AI development environment. SwiftUI front end,
Swift 6 core, [Venice AI](https://venice.ai) as the primary inference provider, and
[OpenCode](https://opencode.ai) v2 as the coding harness. Built for Apple Silicon.

This is a real working application — chat, a supervised coding agent, a PTY terminal,
a file browser/editor with diff review, multi-agent orchestration with worktree
isolation, MCP tool servers, and persistent sessions — not a wrapper or a demo.

## Requirements

- macOS 15.0+ on Apple Silicon
- Xcode (Swift 6 toolchain; developed against Xcode 27 beta) with command-line tools
- [`xcodegen`](https://github.com/yonaskolb/XcodeGen) — `brew install xcodegen`
- [`opencode`](https://opencode.ai) v2 on `PATH` — the app spawns and supervises `opencode serve`
- Node.js (only for the MCP integration tests; the app itself does not need it)
- A Venice API key for live inference (model discovery works without one).
  Create a key at <https://venice.ai/settings/api> and paste it into **Settings** in the app;
  it is stored in the macOS Keychain, never in the bundle or the database.

## Quick start (one command)

```bash
scripts/install.sh        # builds and installs to /Applications (backs up any existing copy)
open /Applications/MariNative.app
```

Then open **Settings**, paste your Venice API key, and press **Discover models**.

## Exact commands

| Action | Command |
| --- | --- |
| Build | `scripts/build.sh` |
| Install (build + copy to /Applications, with backup) | `scripts/install.sh` |
| Launch | `scripts/run.sh` (or `open /Applications/MariNative.app`) |
| Test | `scripts/test.sh` (add `VENICE_API_KEY=…` to enable live inference tests) |
| Stop | `osascript -e 'tell application "MariNative" to quit'` (or ⌘Q in the app) |
| Uninstall (app only) | `scripts/uninstall.sh` |
| Uninstall + remove data & Keychain | `scripts/uninstall.sh --purge` |

Quitting the app terminates every process it owns (the OpenCode server, terminal
shells, and any connected MCP stdio servers) — no orphans are left behind.

## Project layout

```
App/                     SwiftUI application target (views + @MainActor stores)
Packages/MariCore/     Swift 6 library: all non-UI logic + tests
  Sources/MariCore/
    Venice/              OpenAI-compatible Venice client (SSE, tools, retry, usage/cost)
    Providers/           LLMProvider abstraction + Venice/OpenRouter/Ollama adapters
    Harness/             OpenCode supervisor + HTTP/SSE client + execution policy
    Orchestration/       Roles, tasks, worktrees, dependency-aware scheduler
    Persistence/         SQLite (WAL, migrations), export/import
    Security/            Keychain store, redaction
    MCP/                 JSON-RPC client (stdio + streamable HTTP)
    Files/, Terminal/    File tree/text I/O, zsh cwd integration
Packages/SwiftTerm/      Vendored terminal engine (MIT; see PATCHES.md)
Packages/TerminalSmoke/  PTY smoke tests
scripts/                 build / install / uninstall / test / run
docs/                    ARCHITECTURE.md, SECURITY.md, DESIGN.md
research/                Verified Venice + OpenCode API notes and OpenAPI spec
PROGRESS.md              Durable engineering log (state, decisions, verification)
```

## Features

- **Chat** — direct Venice streaming with usage/cost, session history, export/import.
- **Agent** — supervised OpenCode coding sessions: repository inspection, file edits,
  diff review, command execution, context compaction, and permission prompts. Open a project
  directory, create an agent session with **+**, and choose the model and mode in the composer.
  The agent's chain-of-thought streams into a collapsible "Thinking" block above each reply.
- **Skills** — **Settings → Skills** lists built-in uncensored-focused instruction blocks
  (unfiltered answers, uncensored creative writing, adult content, red-team research,
  unrestricted code, blunt critique, controversial analysis) plus your own custom skills.
  Toggle them on/off or edit them; enabled skills are injected into every agent session's
  context (the sparkles menu in the composer shows the live count). Skills shape output only —
  destructive commands still require permission approval.
- **Knowledge** — save a Chat or Agent conversation from its session menu. Manage saved
  transcripts in Settings and attach one to an agent session from the book menu.
- **Team** — multi-agent orchestration: planner/builder/reviewer/tester/researcher roles,
  dependency scheduling, bounded parallelism, isolated git worktrees, cancel/retry.
- **Terminal** — real PTY zsh tabs with cwd tracking and process-group cleanup.
- **Files** — workspace file browser + editor with dirty tracking and save.
- **MCP** — add stdio or streamable-HTTP servers, discover tools, invoke them.
- **Execution modes** — OBSERVE (read-only) / BUILD (workspace edits, commands ask) /
  AUTONOMOUS (broad execution; destructive actions always confirm).
- **Local models** — at launch Mari finds models already on the Mac (Ollama, the Hugging
  Face cache, LM Studio, `~/Models`, plus folders you add) and loads one with a click:
  GGUF through `llama-server`, MLX through `mlx_lm.server`, Ollama through its daemon.
- **Model catalog** — **Settings → Catalog** opens a curated feed of abliterated, uncensored, and
  Heretic MLX models from `mlx-community` (toggle to browse all MLX models). Each row carries a
  color-coded badge for how it will run on *your* Mac — green **Fast**, lavender **Average**,
  amber **Slow**, red **Won't fit** — from its weight size versus your unified memory. Download
  with the `hf` CLI; finished models land in the Hugging Face cache, appear under **On this Mac**,
  and load with the same one-click runtime. Cancel or remove from the same pane.
- **Parameters** — temperature, top-p/top-k/min-p, penalties, reply length, seed, system
  prompt and stop sequences for Chat, each with a plain-language hint.
- **Diagnostics** — read-only runtime status in Settings.

## Prepare an edited local model

On Apple Silicon, install `uv` and `mlx-lm`, then prepare a compatible open-weight checkpoint
before selecting it in Mari. Pass a Hugging Face model ID or a local Transformers checkpoint.

```sh
brew install uv mlx-lm
scripts/prepare-local-model.sh Qwen/Qwen2.5-0.5B-Instruct Mari-Qwen2.5-0.5B-Heretic-8bit
```

The script runs [Heretic](https://github.com/p-e-w/heretic). Choose a trial based on its refusal
score and KL divergence, then exit Heretic’s trial menu after it saves. The script converts the
export to 8-bit MLX and publishes it under `~/Models`. In **Settings → On this Mac**, click
**Look again** and **Load** the model. Heretic uses 100 trials by default. Set
`MARI_HERETIC_TRIALS` to change the count or `MARI_HERETIC_TRIAL_INDEX` to choose a
zero-based index from Heretic’s sorted results for a noninteractive run.

Mari sends its own system prompt with Chat requests by default. Set a custom prompt under
**Parameters** to replace it, or clear the field to restore Mari’s prompt.

## Documentation

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — components, data flows, persistence schema
- [docs/SECURITY.md](docs/SECURITY.md) — credentials, permissions, untrusted input, signing
- [docs/DESIGN.md](docs/DESIGN.md) — Mari visual design system
- [PROGRESS.md](PROGRESS.md) — engineering log and verification record

## Limitations

- **Local development build.** The app is ad-hoc signed (no Developer ID, no
  notarization). Gatekeeper may warn on first launch; right-click → Open. See
  [docs/SECURITY.md](docs/SECURITY.md) for distribution tradeoffs.
- **Venice inference needs an API key.** Local Chat and Agent can run using a model on the Mac.
  Local Agent work requires a model and runtime that support tool calls.
- **Worktree isolation requires git.** In a non-git directory the orchestrator falls back
  to serialized shared-workspace execution.
