---
title: llama.cpp and the agent server need pinned settings for local agent sessions
author: Grey
date: 2026-11-15
cost: { minutes: 42, tokens: 139222 }
id: l-c11bc5a6
scope: repo
status: active
src: agent
---

## Decided
- Local GGUF models load with a 32,768-token context and one request slot unless the user sets a context length. That matches what Mari tells OpenCode and fits the agent prompt.
- The agent config is serialized with sorted keys, so an unchanged config never looks changed.

## Tried and ruled out
- Leaving llama.cpp to pick its own context. It reserved the model's whole 262,144-token training context across four slots: about 12 to 15 GB for a 5.6 GB model on a 24 GB Mac.
- Setting only a context length. With the default four slots each gets a quarter, which is too small for the roughly 26K-token agent prompt.

## Watch out
- A port change between two messages with the same local model means the agent server restarted. That should only happen when the model, reply limit or agent profile changes.
- Small models (0.5B) answer in agent sessions but do not call tools. Test tool calls with a 9B or larger model.

In the code: `LocalModelServer.launchArguments` and `LocalModelServer.defaultContextLength` in `Packages/MariCore/Sources/MariCore/LocalModels/LocalModelServer.swift`; `HarnessLocalProvider.environment` in `Packages/MariCore/Sources/MariCore/Harness/HarnessTypes.swift`; `HarnessStore.connect` compares `currentEnvironment` in `App/HarnessStore.swift`.
