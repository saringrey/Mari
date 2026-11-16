# Design system — Mari

> **Updated 2026-11-15.** Mari now ships eight themes. Every colour, the display face and the corner
> scale come from the selected theme's palette (`App/Themes.swift`); the values below describe
> Tidewater, the default. Pane outlines were removed: surfaces separate by tone. Wallpapers were
> replaced by fourteen theme-coloured shader backgrounds. See PROGRESS.md, "UI pass".


> **User direction (2026-11-14):** match the theme, colors and style identity of
> SarinSwarm (`~/Documents/sarinswarm`), with the colors a little softer. Sleek, elegant, fast.

Mari wears SarinSwarm's **twilight** identity (its night palette, which is what the
user's SarinSwarm is set to): indigo-black panels, lavender-white type, one lavender
accent, Baskerville italic for display, monospaced kickers and figures, short motion.
Each color is SarinSwarm's value moved a step toward neutral: backgrounds lifted off
black, text less stark, the accent and status colors less saturated.
All tokens live in `App/Theme.swift`. The heart mark and heart divider are Mari's own.

## Color

| Token | Value | SarinSwarm source | Use |
| --- | --- | --- | --- |
| `background` | `#0D0C15` | `#080710` | body |
| `backgroundDeep` | `#09080F` | sidebar `rgb(9 7 17)` | sidebars, rails, code wells |
| `panel` / `panelRaised` | `#131120` / `#1A1729` | surface `#12101c`, fill `#17182c` | cards, raised cards |
| `text` | `#ECE9F6` | `#f1efff` | primary text |
| `textSecondary` / `textTertiary` | text @ 66% / 50% | `#bfbed8` | secondary, muted text |
| `accent` / `accentHover` | `#A99BDD` / `#B9ADE6` | `#b4a5ed` | the one filled action per view |
| `onAccent` | `#151228` | glow-deep `#12112a` | label on an accent fill |
| `accentBright` | `#BDB4F2` | glow `#b8b3ff` | links, focus edge, active icons, tint |
| `eyebrow` | `#9E96C6` | | section labels |
| `ornament` | `#CFC7EE` | wordmark ink `#dfd6ff` | heart divider, reply signature, local-model tag |
| `glassFill` / `glassBorder` | `#DCD5FF` @ 5.5% / `#A99FE8` @ 17% | control edge `rgba(170,160,226,.22)` | fields, secondary buttons |
| `hairline` | `#A99FE8` @ 10% | line `rgba(169,159,232,.20)` | rules, card edges |
| `hoverFill` / `selectedFill` | `#DCD5FF` @ 5% / `#B4A5ED` @ 13% | active = glow 12% | row hover, row selection |
| `success` / `warning` / `danger` | `#7CCBA4` / `#DDB877` / `#DE887D` | `#5ec495` / `#d9a748` / `#dd6f63` | status |

Contrast (WCAG): primary text 14.6–16.7:1 on every surface, secondary ≥ 7.0, tertiary
≥ 4.5 (50% is the lightest that passes, do not lower it), eyebrow ≥ 6.4, status colors
≥ 6.6, label on accent 7.3. The app is dark-only (`preferredColorScheme(.dark)`), so
there is no light variant to check.

Depth comes from the surface steps, not from borders: a card is a lighter fill with a
hairline edge.

## Typography

- **Display:** Baskerville italic (`Theme.display` 25pt, `displayLarge` 40pt,
  `displayFont(size:)`), tight tracking. Pane titles, empty states, the wordmark and
  the reply signature. This is SarinSwarm's launcher face.
- **UI:** system sans (`.body` / `.callout` / `.caption`), SF Pro.
- **Kickers:** `SectionHeader` is uppercase SF Mono, 10pt medium, tracking 1.4, in
  `eyebrow`, like SarinSwarm's `.mission-composer-kicker`.
- **Mono:** SF Mono for paths, keys, code, diagnostics and figures (`Theme.numeric`).
- Running text in conversations has 4pt extra line spacing and is capped at
  `readingWidth` (720pt), centred in the pane.

## Geometry and spacing

- One soft rectangle for anything you select or type into: rows `8`, fields and
  menus `10`, cards `12`, message bubbles `16`, composer `20` (all continuous corners).
- True pills (`Theme.pill`) only for buttons, chips and status tags. Use `Theme.pill`,
  not `Capsule()`: a continuous capsule draws flat ticks at its ends when stroked.
- 4pt grid. `panelInset` 12, `contentInset` 16. In the sidebar, rows sit 8pt from the
  edge and pad 8pt, so labels, headers and the wordmark share one left edge at 16pt.

## Motion and speed

- `Theme.quick` (100ms ease-out) for hover, press and focus; `Theme.settle` (220ms
  spring) for the mode switch thumb. SarinSwarm's fast step is 100ms.
- Pulsing status dots and typing dots stop under Reduce Motion.
- No blur, no masks on scrolling content: `.scrollEdgeFade(on:)` paints two small
  gradients in the surface color over the edges instead of masking the scroll view,
  which would push every scrolled frame through an offscreen pass.
- Conversations are `LazyVStack`s; the empty-state glow is one static gradient.

## Components (`App/Theme.swift`, `App/Conversation.swift`)

- `.buttonStyle(.mari(kind, size:))`: `primary` (filled accent with a dark label, one per view), `secondary`
  (glass), `quiet` (text until hovered), `danger`. All have hover, press and disabled
  states. `PillButton` is a thin wrapper.
- `IconButton`: icon-only, no chrome until hovered.
- `.rowHighlight(selected:)`: list rows (sessions, files, settings rail, tabs).
- `.fieldStyle(focused:radius:)`: text fields and menu buttons; the edge turns lavender on focus.
- `.panelStyle(raised:)`: cards. Lists of like items are one card with `Hairline`
  separators, not a stack of separate cards.
- `SectionHeader`, `Hairline`, `StatusDot`, `ReadoutRow` (label left, figure right).
- `MessageRow`: the person's words in a soft bubble on the right; replies as plain text
  on the left under a small heart signature. `ReplyText` renders inline Markdown
  and puts fenced code in a `CodeBlock` with a Copy button.
- `ComposerBar`: shared by Chat and Agent; grows to six lines, send becomes stop.
- `EmptyStateView` + `HeroGlow`, `NoticeRow`, `.scrollEdgeFade()`, `.readingColumn()`.
- `MariHeartMark(color:size:)`: the Mari mark, a single-stroke open heart holding a
  two-crest sea wave ("mari" = seas). Geometry is shared via `MariHeartGeometry`.
- `DecoDivider()`: tapered hairlines, two dots and a small open heart, in `ornament`. It is
  ornament: use it once per surface (sheet header, inspector), `Hairline` elsewhere.
- App icon: `App/Assets.xcassets/AppIcon.appiconset`, rendered from the same geometry
  by `swift scripts/assets/render-icon.swift .` (lavender-white heart, lavender wave, indigo tile).

## Principles

- Indigo-black panels under lavender-white type; lavender for action and emphasis.
- One filled button per view. Everything else is glass or text.
- Baskerville italic display against sans UI and mono kickers; capsule buttons, soft-rectangle rows and fields.
- Ornament is rare: one heart divider per surface.
- Every interactive element answers the pointer (hover) and the keyboard (focus).
- Empty states read "Ready when you are".
- Status is communicated with `StatusDot` + text, never color alone.
