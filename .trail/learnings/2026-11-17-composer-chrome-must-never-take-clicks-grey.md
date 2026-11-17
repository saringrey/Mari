---
title: Composer chrome must never take clicks over the field
author: Grey
date: 2026-11-17
branch: main
cost: { minutes: 1, tokens: 1138 }
id: l-fd32d5ec
scope: repo
status: active
src: agent
touches:
  - App/Conversation.swift
---

## Decided
Decoration on the composer card (tint, focus rim, travelling glow) is drawn behind the content or marked as not hit-testable, because a filled or hit-testable layer on top takes every click meant for the field, the Build/Observe/Autonomous menu, attach and send.

## Tried and ruled out
Fixing only the glow modifier was not enough, because two separate layers swallowed the clicks: `.allowsHitTesting(false)` applied to the whole glow modifier (it disabled the content, not just the glow), and a filled shape added as an overlay for a faint tint. The top bar still worked, which made it look like a focus problem rather than hit testing.

## Watch out
Test with real clicks, because setting the field's text through accessibility succeeds even while every mouse click is blocked. The in-app debug driver (`MARI_DEBUG_DIR`, `click x y`, `shot name`) posts clicks into Mari's own window, which also rules out another app's invisible window.

In the code: App/Conversation.swift `composerCard` and `PerimeterGlow`.
