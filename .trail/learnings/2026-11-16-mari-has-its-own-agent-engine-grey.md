---
title: Mari has its own agent engine; OpenCode is optional
author: Grey
date: 2026-11-16
branch: builtin-agent
id: l-4222a0f7
scope: repo
status: active
src: agent
touches:
  - App/AgentView.swift
  - App/DebugDriver.swift
  - App/HarnessStore.swift
  - App/MariNativeApp.swift
  - App/ModelMonitor.swift
  - App/ModelsHub.swift
  - App/ParameterEditor.swift
  - App/RootView.swift
  - App/SettingsView.swift
  - PROGRESS.md
---

## Decided
- Agent sessions run on Mari's built-in engine by default and on OpenCode only when chosen. A session keeps the engine that created it.
- The built-in engine reports through the same events as OpenCode, so permissions, the transcript, the monitor and saving are one code path.
- In Observe mode the model is not offered any tool that changes things, instead of being offered them and refused.

## Tried and ruled out
- Keeping OpenCode as the only engine with a private profile. It still cost about 26K tokens of prompt per request and needed the program installed.
- Refusing writes at call time in read-only sessions. Models kept retrying; removing the tools stopped it.

## Watch out
- Paths must be compared after resolving symlinks, including for files that do not exist yet, or a project under /tmp is seen as outside itself.
- A stopped run can leave a tool call without a result; the next request fails unless one is filled in.
- Only edits made by the engine's own write and edit tools appear in the diff view, not files changed by commands.

In the code: `NativeAgent` and `NativeAgentTools` in `Packages/MariCore/Sources/MariCore/Agent/NativeAgent.swift`; `AgentEngine`, `HarnessStore.sendNative` and `HarnessStore.engine` in `App/HarnessStore.swift`; `AppState.nativeAgentRoute` in `App/MariNativeApp.swift`.
