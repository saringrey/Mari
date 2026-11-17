import SwiftUI

/// The small flourish that belongs to one theme and no other.
enum ThemeGimmick: String, Equatable, CaseIterable {
    /// The wave inside the heart rolls while an agent or a reply is working.
    case tide
    /// A block cursor blinks after the wordmark and faint scanlines cross the chrome.
    case cursor
    /// Sparks rise through the sidebar.
    case embers
    /// Slow snowfall in the sidebar.
    case snow
    /// Petals drift down the sidebar.
    case petals
    /// The mark is stamped as a solid chip; nothing moves.
    case stamp
    /// The wordmark splits into two offset colour plates.
    case chromatic
    /// Plankton glimmer on and off in the sidebar.
    case plankton

    var displayName: String {
        switch self {
        case .tide: return "Tide"
        case .cursor: return "Cursor"
        case .embers: return "Embers"
        case .snow: return "Snow"
        case .petals: return "Petals"
        case .stamp: return "Stamp"
        case .chromatic: return "Chromatic"
        case .plankton: return "Plankton"
        }
    }
}

/// Every colour, face and proportion a theme decides. Views read these through `Theme`.
struct ThemePalette {
    var background: UInt32
    var backgroundDeep: UInt32
    var panel: UInt32
    var panelRaised: UInt32
    var text: UInt32
    var onAccent: UInt32
    var accent: UInt32
    var accentHover: UInt32
    var accentBright: UInt32
    /// Second voice, used by shaders and by gimmicks. Never for controls.
    var secondary: UInt32
    var eyebrow: UInt32
    var ornament: UInt32
    /// Base hue for translucent fills and hairlines.
    var tint: UInt32
    var line: UInt32
    var success: UInt32
    var warning: UInt32
    var danger: UInt32
    /// Close, minimise, zoom.
    var lights: [UInt32]
    /// PostScript name of the display face; nil uses the system face in `displayDesign`.
    var displayFace: String?
    var displayDesign: Font.Design = .default
    var displayWeight: Font.Weight = .regular
    /// Multiplies every corner radius. Phosphor is nearly square, Sakura is soft.
    var radiusScale: CGFloat = 1
    var gimmick: ThemeGimmick
    var background0: WorkspaceBackground
    /// ANSI colours for the terminal: 8 normal then 8 bright.
    var ansi: [UInt32]
}

enum AppTheme: String, CaseIterable, Identifiable {
    case tidewater, phosphor, ember, glacier, sakura, graphite, vapor, abyss, custom

    var id: Self { self }

    var name: String {
        switch self {
        case .tidewater: return "Tidewater"
        case .phosphor: return "Phosphor"
        case .ember: return "Ember"
        case .glacier: return "Glacier"
        case .sakura: return "Sakura"
        case .graphite: return "Graphite"
        case .vapor: return "Vapor"
        case .abyss: return "Abyss"
        case .custom: return "Custom"
        }
    }

    /// One line on what the theme is and what its flourish does.
    var note: String {
        switch self {
        case .tidewater: return "Indigo and lavender. The wave in the heart rolls while Mari works."
        case .phosphor: return "Green on black, square corners. A cursor blinks after the name."
        case .ember: return "Charcoal and coal orange. Sparks rise in the sidebar."
        case .glacier: return "Blue-black and ice. Snow falls in the sidebar."
        case .sakura: return "Plum and blossom pink. Petals drift down the sidebar."
        case .graphite: return "Neutral greys, one white accent, nothing moving."
        case .vapor: return "Violet with magenta and cyan. The name prints off-register."
        case .abyss: return "Deep-sea teal. Plankton glimmer in the sidebar."
        case .custom: return "Your own colours, corners, typeface and flourish."
        }
    }

    var palette: ThemePalette {
        switch self {
        case .tidewater:
            return ThemePalette(
                background: 0x0D0C15, backgroundDeep: 0x09080F, panel: 0x131120, panelRaised: 0x1C1930,
                text: 0xECE9F6, onAccent: 0x151228,
                accent: 0xA99BDD, accentHover: 0xB9ADE6, accentBright: 0xBDB4F2, secondary: 0x5FA8B8,
                eyebrow: 0x9E96C6, ornament: 0xCFC7EE, tint: 0xDCD5FF, line: 0xA99FE8,
                success: 0x7CCBA4, warning: 0xDDB877, danger: 0xDE887D,
                lights: [0xD98BA8, 0xC9B6F0, 0x8FB6E8],
                displayFace: "Baskerville-Italic", gimmick: .tide, background0: .ghost,
                ansi: [0x1A1729, 0xDE887D, 0x7CCBA4, 0xDDB877, 0x8FA6E8, 0xB4A5ED, 0x86C6D6, 0xCFCBDD,
                       0x5D5876, 0xEBA198, 0x9BDDBC, 0xE9CD99, 0xAEBFF2, 0xCDC2F6, 0xA6DAE6, 0xECE9F6])
        case .phosphor:
            return ThemePalette(
                background: 0x050805, backgroundDeep: 0x020402, panel: 0x0A110A, panelRaised: 0x101A10,
                text: 0xB6F5B0, onAccent: 0x031003,
                accent: 0x3FD95B, accentHover: 0x5EE877, accentBright: 0x7CFF8F, secondary: 0x1F7A33,
                eyebrow: 0x4FA65C, ornament: 0x8AE894, tint: 0x7CFF8F, line: 0x3FD95B,
                success: 0x7CFF8F, warning: 0xE6D75A, danger: 0xFF6B57,
                lights: [0x2E8B3F, 0x3FD95B, 0x9DFFA9],
                displayFace: "Menlo-Bold", radiusScale: 0.2, gimmick: .cursor, background0: .glyphRain,
                ansi: [0x0A110A, 0xFF6B57, 0x3FD95B, 0xE6D75A, 0x4FB8A0, 0x8AE894, 0x5EE8C0, 0xB6F5B0,
                       0x2F4A32, 0xFF8A7A, 0x7CFF8F, 0xF2E88A, 0x7AD6C0, 0xB3FFBB, 0x9DFFE0, 0xE2FFE0])
        case .ember:
            return ThemePalette(
                background: 0x120F0D, backgroundDeep: 0x0C0A08, panel: 0x1A1512, panelRaised: 0x241D18,
                text: 0xF3E9DF, onAccent: 0x1E0F05,
                accent: 0xE8813F, accentHover: 0xF09556, accentBright: 0xFFA869, secondary: 0xB5341F,
                eyebrow: 0xB98F70, ornament: 0xF2C9A0, tint: 0xFFD9B8, line: 0xE8A070,
                success: 0x9CC98A, warning: 0xF0C060, danger: 0xE4604E,
                lights: [0xC8402A, 0xE8813F, 0xF2C060],
                displayFace: "Didot-Bold", radiusScale: 0.8, gimmick: .embers, background0: .blackHole,
                ansi: [0x241D18, 0xE4604E, 0x9CC98A, 0xF0C060, 0x7DA3C4, 0xC98BB0, 0x7FC2B4, 0xD9CCBF,
                       0x5E5148, 0xF07E6C, 0xB6DDA6, 0xF7D488, 0x9DBDDA, 0xDDA8C8, 0xA0D8CC, 0xF3E9DF])
        case .glacier:
            return ThemePalette(
                background: 0x0A1016, backgroundDeep: 0x070B10, panel: 0x101922, panelRaised: 0x17232F,
                text: 0xE4EFF6, onAccent: 0x06202A,
                accent: 0x7CC4DE, accentHover: 0x93D1E8, accentBright: 0xA8E0F2, secondary: 0x6FD9B4,
                eyebrow: 0x7FA3B8, ornament: 0xC4E6F2, tint: 0xCFEFFF, line: 0x8FCBE8,
                success: 0x7FD9B0, warning: 0xE6CF8A, danger: 0xE88A93,
                lights: [0x6E8FA8, 0x8FC6DE, 0xD6F1FA],
                displayFace: "AvenirNext-UltraLight", radiusScale: 1.15, gimmick: .snow, background0: .aurora,
                ansi: [0x17232F, 0xE88A93, 0x7FD9B0, 0xE6CF8A, 0x7CA8E8, 0xA99BDD, 0x7CC4DE, 0xC9D8E2,
                       0x4E6272, 0xF2A4AC, 0x9CE6C6, 0xF0DDA6, 0x9CC0F2, 0xC2B6EA, 0xA8E0F2, 0xE4EFF6])
        case .sakura:
            return ThemePalette(
                background: 0x150F14, backgroundDeep: 0x0F0A0E, panel: 0x1D151B, panelRaised: 0x281D25,
                text: 0xF6EAF0, onAccent: 0x2A0F1C,
                accent: 0xE99BB8, accentHover: 0xF0AFC7, accentBright: 0xF7C0D4, secondary: 0x9B7FC9,
                eyebrow: 0xB893A6, ornament: 0xF5D3DF, tint: 0xFFDCEA, line: 0xE8A6C0,
                success: 0x9CCFA8, warning: 0xE9C98A, danger: 0xE8807A,
                lights: [0xE9869F, 0xF2B8CC, 0xC9A8E0],
                displayFace: "HoeflerText-Italic", radiusScale: 1.35, gimmick: .petals, background0: .dither,
                ansi: [0x281D25, 0xE8807A, 0x9CCFA8, 0xE9C98A, 0x8FA6E0, 0xC9A0DC, 0x8FCBC6, 0xDDCDD5,
                       0x64525C, 0xF29C96, 0xB6E0C0, 0xF2D8A6, 0xAEC0EC, 0xDDBCEA, 0xAEDDD8, 0xF6EAF0])
        case .graphite:
            return ThemePalette(
                background: 0x121212, backgroundDeep: 0x0C0C0C, panel: 0x191919, panelRaised: 0x222222,
                text: 0xEDEDED, onAccent: 0x111111,
                accent: 0xE4E4E4, accentHover: 0xF2F2F2, accentBright: 0xFFFFFF, secondary: 0x7A7A7A,
                eyebrow: 0x9A9A9A, ornament: 0xCFCFCF, tint: 0xFFFFFF, line: 0xFFFFFF,
                success: 0x8FCB9B, warning: 0xD9C27A, danger: 0xE0776E,
                lights: [0x5A5A5A, 0x8C8C8C, 0xD8D8D8],
                displayFace: "HelveticaNeue-CondensedBlack", radiusScale: 0.6, gimmick: .stamp,
                background0: .halftone,
                ansi: [0x222222, 0xE0776E, 0x8FCB9B, 0xD9C27A, 0x8AA8D8, 0xB8A0D0, 0x8AC4C4, 0xCFCFCF,
                       0x5C5C5C, 0xEE958D, 0xAADDB4, 0xE8D49A, 0xA8C0E6, 0xCDB8E0, 0xA8D8D8, 0xEDEDED])
        case .vapor:
            return ThemePalette(
                background: 0x0E0B1E, backgroundDeep: 0x090716, panel: 0x161230, panelRaised: 0x1F1A40,
                text: 0xF1ECFF, onAccent: 0x1F0718,
                accent: 0xF062A6, accentHover: 0xF57DB7, accentBright: 0xFF8FC6, secondary: 0x4FD8E0,
                eyebrow: 0x9D8FD0, ornament: 0x9BEAF0, tint: 0xE6DCFF, line: 0xB69CFF,
                success: 0x6FE0B8, warning: 0xF5D06A, danger: 0xFF6F7D,
                lights: [0xF062A6, 0xF5D06A, 0x4FD8E0],
                displayFace: "Futura-Bold", radiusScale: 0.9, gimmick: .chromatic, background0: .gridHorizon,
                ansi: [0x1F1A40, 0xFF6F7D, 0x6FE0B8, 0xF5D06A, 0x7C8CFF, 0xF062A6, 0x4FD8E0, 0xD6CCF2,
                       0x5A4F8C, 0xFF93A0, 0x94EDCE, 0xFADF94, 0xA0ACFF, 0xFF8FC6, 0x86E8EE, 0xF1ECFF])
        case .abyss:
            return ThemePalette(
                background: 0x061012, backgroundDeep: 0x030A0B, panel: 0x0B191C, panelRaised: 0x112428,
                text: 0xDDF3F0, onAccent: 0x02201C,
                accent: 0x3FCFB6, accentHover: 0x5CDCC6, accentBright: 0x7CEBD8, secondary: 0x3A7BD5,
                eyebrow: 0x6FA39C, ornament: 0xB0EDE2, tint: 0xC8FFF5, line: 0x5CDCC6,
                success: 0x7CEBB0, warning: 0xE3CF7A, danger: 0xEA7C7C,
                lights: [0x2A8FA0, 0x3FCFB6, 0xB0EDE2],
                displayFace: "Optima-Regular", radiusScale: 1.1, gimmick: .plankton, background0: .nebula,
                ansi: [0x112428, 0xEA7C7C, 0x7CEBB0, 0xE3CF7A, 0x5C9CE8, 0xA890DC, 0x3FCFB6, 0xC4DAD6,
                       0x44605C, 0xF29A9A, 0x9CF2C6, 0xEEDD9C, 0x86B8F2, 0xC2AEEA, 0x7CEBD8, 0xDDF3F0])
        case .custom:
            return CustomThemeSettings.defaults.palette
        }
    }
}

// MARK: - Custom theme

/// Everything the custom theme lets the user decide. Stored as plain hex values so it
/// round-trips through UserDefaults without dragging SwiftUI types into persistence.
struct CustomThemeSettings: Codable, Equatable {
    var background: UInt32 = 0x0E0D14
    var panel: UInt32 = 0x16141F
    var text: UInt32 = 0xEDEAF6
    var accent: UInt32 = 0x8F86D8
    var accentBright: UInt32 = 0xB9B0F5
    var secondary: UInt32 = 0x5FA8B8
    var ornament: UInt32 = 0xD7D0F2
    var radiusScale: Double = 1.0
    var design: String = "default"
    var gimmick: String = ThemeGimmick.tide.rawValue

    static let defaults = CustomThemeSettings()

    private static let key = "customTheme"

    static func load() -> CustomThemeSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(CustomThemeSettings.self, from: data) else {
            return .defaults
        }
        return saved
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    var fontDesign: Font.Design {
        switch design {
        case "serif": return .serif
        case "rounded": return .rounded
        case "monospaced": return .monospaced
        default: return .default
        }
    }

    /// The theme's full palette, derived from the wells the user controls so the whole
    /// interface — surfaces, type tiers, controls, terminal — follows the choice.
    var palette: ThemePalette {
        let deep = HexColor.darken(background, 0.30)
        let raised = HexColor.lighten(panel, 0.07)
        let onAccent: UInt32 = HexColor.luminance(accent) > 0.55 ? HexColor.darken(accent, 0.85) : 0xFFFFFF
        let eyebrow = HexColor.mix(text, background, 0.55)
        let tint = HexColor.lighten(accentBright, 0.10)
        let success: UInt32 = 0x84CBA0
        let warning: UInt32 = 0xDFBC7C
        let danger: UInt32 = 0xE28179
        let terminals = [deep, danger, success, warning, secondary, accent, HexColor.lighten(secondary, 0.2),
                         HexColor.lighten(text, 0.1),
                         HexColor.mix(text, background, 0.55), HexColor.lighten(danger, 0.2),
                         HexColor.lighten(success, 0.2), HexColor.lighten(warning, 0.2),
                         HexColor.lighten(secondary, 0.35), HexColor.lighten(accent, 0.3),
                         HexColor.lighten(accentBright, 0.2), HexColor.lighten(text, 0.3)]
        return ThemePalette(
            background: background, backgroundDeep: deep, panel: panel, panelRaised: raised,
            text: text, onAccent: onAccent,
            accent: accent, accentHover: HexColor.lighten(accent, 0.10), accentBright: accentBright,
            secondary: secondary, eyebrow: eyebrow, ornament: ornament, tint: tint, line: accent,
            success: success, warning: warning, danger: danger,
            lights: [danger, warning, accentBright],
            displayFace: nil, displayDesign: fontDesign, displayWeight: .regular,
            radiusScale: CGFloat(radiusScale),
            gimmick: ThemeGimmick(rawValue: gimmick) ?? .tide,
            background0: .none,
            ansi: terminals)
    }
}

/// The selected theme. Views never read this directly; they read `Theme`, whose
/// accessors go through `palette` so SwiftUI redraws anything that used a colour.
@MainActor
@Observable
final class ThemeStore {
    static let shared = ThemeStore()
    private static let key = "appTheme"

    private(set) var theme: AppTheme
    private(set) var palette: ThemePalette
    private(set) var custom: CustomThemeSettings

    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.key).flatMap(AppTheme.init(rawValue:))
        let loadedCustom = CustomThemeSettings.load()
        let selected = saved ?? .tidewater
        custom = loadedCustom
        theme = selected
        palette = selected == .custom ? loadedCustom.palette : selected.palette
    }

    func select(_ newTheme: AppTheme) {
        guard newTheme != theme else { return }
        theme = newTheme
        palette = newTheme == .custom ? custom.palette : newTheme.palette
        UserDefaults.standard.set(newTheme.rawValue, forKey: Self.key)
    }

    /// Rebuilds the live palette from edited custom values, without reselecting the theme.
    func updateCustom(_ settings: CustomThemeSettings) {
        custom = settings
        settings.save()
        if theme == .custom { palette = settings.palette }
    }
}

// MARK: - Gimmicks

/// Drifting particles for the themes whose flourish is weather: embers, snow, petals, plankton.
/// Positions are a pure function of time, so nothing is stored between frames.
struct ThemeParticles: View {
    let gimmick: ThemeGimmick
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var count: Int {
        switch gimmick {
        case .embers: return 14
        case .snow: return 22
        case .petals: return 9
        case .plankton: return 18
        default: return 0
        }
    }

    var body: some View {
        if count > 0, !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: scenePhase != .active)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                Canvas { canvas, size in
                    for index in 0..<count {
                        draw(index, at: time, in: size, on: &canvas)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Stable pseudo-random number in 0..<1 for a particle and a channel.
    private func noise(_ index: Int, _ channel: Int) -> Double {
        let value = sin(Double(index) * 127.1 + Double(channel) * 311.7) * 43758.5453
        return value - value.rounded(.down)
    }

    private func draw(_ index: Int, at time: Double, in size: CGSize, on canvas: inout GraphicsContext) {
        let seedX = noise(index, 0), seedSpeed = noise(index, 1), seedPhase = noise(index, 2), seedSize = noise(index, 3)
        switch gimmick {
        case .embers:
            let period = 7 + seedSpeed * 9
            let progress = ((time / period) + seedPhase).truncatingRemainder(dividingBy: 1)
            let x = seedX * size.width + sin(time * 0.9 + seedPhase * 6) * 7
            let y = size.height * (1 - progress)
            let radius = 0.7 + seedSize * 1.1
            let fade = sin(progress * .pi)
            canvas.fill(Path(ellipseIn: CGRect(x: x, y: y, width: radius * 2, height: radius * 2)),
                        with: .color(Theme.accentBright.opacity(0.55 * fade)))
        case .snow:
            let period = 14 + seedSpeed * 16
            let progress = ((time / period) + seedPhase).truncatingRemainder(dividingBy: 1)
            let x = seedX * size.width + sin(time * 0.35 + seedPhase * 6) * 10
            let radius = 0.6 + seedSize * 1.0
            canvas.fill(Path(ellipseIn: CGRect(x: x, y: size.height * progress, width: radius * 2, height: radius * 2)),
                        with: .color(Theme.text.opacity(0.10 + seedSize * 0.16)))
        case .petals:
            let period = 16 + seedSpeed * 14
            let progress = ((time / period) + seedPhase).truncatingRemainder(dividingBy: 1)
            let x = seedX * size.width + sin(time * 0.5 + seedPhase * 6) * 16
            let y = size.height * progress
            let length = 5 + seedSize * 4
            var petal = Path()
            petal.move(to: CGPoint(x: 0, y: -length / 2))
            petal.addQuadCurve(to: CGPoint(x: 0, y: length / 2), control: CGPoint(x: length * 0.62, y: 0))
            petal.addQuadCurve(to: CGPoint(x: 0, y: -length / 2), control: CGPoint(x: -length * 0.62, y: 0))
            let spin = CGAffineTransform(translationX: x, y: y).rotated(by: time * (0.3 + seedSpeed * 0.5) + seedPhase * 6)
            canvas.fill(petal.applying(spin), with: .color(Theme.accent.opacity(0.20 + seedSize * 0.16)))
        case .plankton:
            let x = seedX * size.width + sin(time * 0.12 + seedPhase * 6) * 12
            let y = noise(index, 4) * size.height + cos(time * 0.10 + seedSpeed * 6) * 14
            let glow = pow(max(0, sin(time * (0.35 + seedSpeed * 0.5) + seedPhase * 6)), 3)
            let radius = 0.8 + seedSize * 1.0
            canvas.fill(Path(ellipseIn: CGRect(x: x, y: y, width: radius * 2, height: radius * 2)),
                        with: .color(Theme.accentBright.opacity(0.08 + 0.5 * glow)))
        default:
            break
        }
    }
}

/// Faint horizontal scanlines for the Phosphor theme's chrome.
struct Scanlines: View {
    var body: some View {
        Canvas { canvas, size in
            var y: CGFloat = 0
            while y < size.height {
                canvas.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.black.opacity(0.22)))
                y += 3
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The app's name, set in the theme's display face with the theme's flourish applied.
struct Wordmark: View {
    var size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let label = Text("Mari").font(Theme.displayFont(size: size)).lineLimit(1).minimumScaleFactor(0.3)
        switch Theme.gimmick {
        case .chromatic:
            ZStack {
                label.foregroundStyle(Theme.secondary).offset(x: -size * 0.035, y: size * 0.02)
                label.foregroundStyle(Theme.accent).offset(x: size * 0.035, y: -size * 0.02)
                label.foregroundStyle(Theme.text)
            }
        case .cursor:
            HStack(alignment: .lastTextBaseline, spacing: size * 0.08) {
                label.foregroundStyle(Theme.text)
                TimelineView(.periodic(from: .now, by: 0.55)) { context in
                    let on = reduceMotion || Int(context.date.timeIntervalSinceReferenceDate / 0.55).isMultiple(of: 2)
                    Rectangle().fill(Theme.accentBright.opacity(on ? 1 : 0))
                        .frame(width: size * 0.42, height: size * 0.74)
                }
            }
        default:
            label.foregroundStyle(Theme.text)
        }
    }
}
