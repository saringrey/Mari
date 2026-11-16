---
title: "A signed-in OpenCode account can refuse Mari's local model provider"
author: Grey
date: 2026-11-15
cost: { minutes: 1, tokens: 2334 }
id: l-196945be
scope: repo
status: active
src: agent
---

## Decided
- "Model unavailable: mari-local/checkpoint" is OpenCode refusing the provider, not a missing model. Mari explains that and offers an opt-in private agent profile instead of working around it silently.
- The private profile is off by default, because it also drops the account's MCP servers and saved sessions.

## Tried and ruled out
- Adding an allow rule for the provider in Mari's own inline config. The account's rule still wins.
- Looking for a fault in how Mari declares the provider. The same config registers and runs once the account is out of the picture.

## Watch out
- Sessions belong to the profile that created them. After switching, an old session cannot be continued and needs a new one.
- Switching restarts the agent server straight away, so the next session is created where it will run.

In the code: the account supplies a managed config document with policies `provider.use * -> deny` (GET /api/config shows it first, with no path). `HarnessLocalProvider.privateProfileEnvironment` in `Packages/MariCore/Sources/MariCore/Harness/HarnessTypes.swift` sets XDG_DATA_HOME, XDG_CONFIG_HOME, XDG_STATE_HOME and XDG_CACHE_HOME under Application Support/MariNative/opencode-profile. `HarnessStore.usesPrivateProfile` in `App/HarnessStore.swift` applies it in `effectiveEnvironment`; the "Model unavailable" prefix is mapped to the explanation in `HarnessStore.handle`.
