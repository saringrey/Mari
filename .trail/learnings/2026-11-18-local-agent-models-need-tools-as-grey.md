---
title: "Local agent models need tools as a text <tool_call> protocol, not just OpenAI structured tools"
author: Grey
date: 2026-11-18
branch: workspace-ui-pass
cost: { minutes: 8, tokens: 206091 }
id: l-7a61c548
scope: repo
status: active
src: agent
touches:
  - App/AccountSettings.swift
  - App/AgentView.swift
  - App/Appearance.swift
  - App/Conversation.swift
  - App/DebugDriver.swift
  - App/HarnessStore.swift
  - App/LocalModelsView.swift
  - App/MCPPresets.swift
  - App/MCPView.swift
  - App/MariNativeApp.swift
---

## Decided
For non-Venice (local) dialects, the NativeAgent gives the model its tools as text in the system prompt and parses <tool_call>{"name":...,"arguments":{...}}</tool_call> blocks back out. Structured OpenAI `tools` are now sent only for the Venice dialect.

**Why:** Venice models are gated on `supportsTools`, but local models were always handed tools only through the OpenAI `tools` field. Most local GGUF chat templates (llama.cpp/MLX) don't support structured tool calls, so the server effectively drops `tools`. The prompt still told the model to "use the structured interface" and that "printing a JSON example cannot perform an action", leaving a weak model no working way to act — so it paraphrased its own tool list as prose ("To make a script... you can use the following functions: 1. Read File...") and degenerated (repeating "Edit File"). That was the user-reported "agent isn't making sense" output.

## Watch out
- `callsWrittenAsText` already existed and the engine already fell back to it when structured calls were empty, so the parse path was there — what was missing was telling the model to emit the blocks and giving it the tool list in text. The base `agentInstructions` sentence discouraging printed JSON was actively counterproductive for local models and was removed.
- The text protocol intentionally does NOT send structured `tools` for local, to avoid the server inlining a second, differently-shaped tool list that competes with the prompt's.

## In the code
- `NativeAgentTools.systemPrompt(...)` gained a `dialect:` param; `textToolProtocol(readOnly:)` renders the tools + <tool_call> format for local dialects. (Packages/MariCore/Sources/MariCore/Agent/NativeAgent.swift)
- `NativeAgent.step()` sends `tools:` only when `dialect == .venice`.
- Caller passes `route.dialect` (App/HarnessStore.swift ~line 478); base brief updated (App/MariNativeApp.swift agentInstructions).
