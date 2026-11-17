import CoreGraphics
import SwiftUI

/// The animated backgrounds. Each is one shader in WorkspaceShaders.metal, coloured by the theme.
enum WorkspaceBackground: String, CaseIterable, Identifiable {
    case dither, ghost, blackHole, starfield, aurora, gridHorizon, glyphRain
    case tvStatic, halftone, hexPulse, cells, contours, nebula, liquid
    case none

    var id: Self { self }

    var name: String {
        switch self {
        case .dither: return "Dither"
        case .ghost: return "Ghost"
        case .blackHole: return "Black Hole"
        case .starfield: return "Starfield"
        case .aurora: return "Aurora"
        case .gridHorizon: return "Grid Horizon"
        case .glyphRain: return "Glyph Rain"
        case .tvStatic: return "Static"
        case .halftone: return "Halftone"
        case .hexPulse: return "Hex Pulse"
        case .cells: return "Cells"
        case .contours: return "Contours"
        case .nebula: return "Nebula"
        case .liquid: return "Liquid"
        case .none: return "None"
        }
    }

    fileprivate var shaderName: String? {
        switch self {
        case .dither: return "bgDither"
        case .ghost: return "bgGhost"
        case .blackHole: return "bgBlackHole"
        case .starfield: return "bgStarfield"
        case .aurora: return "bgAurora"
        case .gridHorizon: return "bgGridHorizon"
        case .glyphRain: return "bgGlyphRain"
        case .tvStatic: return "bgStatic"
        case .halftone: return "bgHalftone"
        case .hexPulse: return "bgHexPulse"
        case .cells: return "bgCells"
        case .contours: return "bgContours"
        case .nebula: return "bgNebula"
        case .liquid: return "bgLiquid"
        case .none: return nil
        }
    }
}

struct WorkspaceAppearance: DynamicProperty {
    /// Empty means "whatever the theme ships with".
    @AppStorage("workspaceBackground") var backgroundChoice = ""
    @AppStorage("workspaceBackgroundStrength") var brightness = 0.70
    @AppStorage("workspaceMotion") var motion = true
    @AppStorage("workspaceMotionSpeed") var speed = 0.60
    @AppStorage("workspaceGlassOpacity") var glassOpacity = 0.78
    @AppStorage("workspaceDither") var dither = 0.30
    /// Turns the background's accent hues slowly through the spectrum instead of holding the theme's.
    @AppStorage("workspaceSpectrum") var spectrum = false

    @MainActor var background: WorkspaceBackground {
        WorkspaceBackground(rawValue: backgroundChoice) ?? Theme.hex.background0
    }

    func reset() {
        backgroundChoice = ""
        brightness = 0.70
        motion = true
        speed = 0.60
        glassOpacity = 0.78
        dither = 0.30
        spectrum = false
    }
}

struct WorkspaceBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var startedAt = Date.now
    let appearance: WorkspaceAppearance
    /// Draws this background instead of the selected one (picker thumbnails).
    var override: WorkspaceBackground?
    var preview = false

    var body: some View {
        let background = override ?? appearance.background
        GeometryReader { geometry in
            let size = geometry.size
            if let name = background.shaderName {
                let allowsMotion = appearance.motion && !reduceMotion
                let moves = allowsMotion && (scenePhase == .active || preview)
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moves)) { context in
                    // A still frame is taken a little way in, where every shader has something to show.
                    let time = allowsMotion ? context.date.timeIntervalSince(startedAt) * appearance.speed * 4 + 20 : 20
                    // The colour toggle: the two tints travel around the colour wheel, so the
                    // same field reads differently without losing the theme's identity.
                    let accent = appearance.spectrum
                        ? Color(hex: HexColor.rotateHue(Theme.hex.accent, turns: time * 0.010))
                        : Theme.accent
                    let voice = appearance.spectrum
                        ? Color(hex: HexColor.rotateHue(Theme.hex.secondary, turns: 0.5 + time * 0.010))
                        : Theme.secondary
                    Rectangle().fill(Theme.background).colorEffect(Shader(
                        function: ShaderFunction(library: .default, name: name),
                        arguments: [
                            .float2(Float(size.width), Float(size.height)),
                            .float(Float(time)),
                            .float(Float(appearance.brightness)),
                            .color(Theme.background), .color(accent), .color(voice),
                        ]))
                }
            } else {
                Theme.background
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// The translucent surface behind sidebars and bars: a flat wash with a faint moving dither.
struct WorkspaceGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    let appearance: WorkspaceAppearance
    var minimumOpacity = 0.0
    var textureStrength = 1.0

    /// Two phases of a 4×4 Bayer tile. The pixels start transparent and the lit ones are white,
    /// so the theme tints them without regenerating the image.
    private static let ditherTiles = [0, 1].map { phase in
        let bayer = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
        let pixels: [UInt8] = bayer.indices.flatMap { index -> [UInt8] in
            let shifted = (index / 4) * 4 + (index + phase) % 4
            return bayer[shifted] < 5 ? [255, 255, 255, 36] : [0, 0, 0, 0]
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                  width: 4, height: 4, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 16,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return Image?.none }
        return Image(decorative: image, scale: 1)
    }

    var body: some View {
        let opacity = reduceTransparency ? 1 : max(minimumOpacity, appearance.glassOpacity)
        let intensity = appearance.dither * textureStrength
        let interval = 0.55 / max(appearance.speed, 0.20)
        let animates = appearance.motion && !reduceMotion && scenePhase == .active && intensity > 0
        ZStack {
            Theme.backgroundDeep.opacity(opacity)
            if intensity > 0 && !reduceTransparency {
                TimelineView(.animation(minimumInterval: interval, paused: !animates)) { context in
                    let phase = animates && Int(context.date.timeIntervalSinceReferenceDate / interval).isMultiple(of: 2)
                    if let tile = Self.ditherTiles[phase ? 1 : 0] {
                        Rectangle().fill(ImagePaint(image: tile)).colorMultiply(Theme.accent).opacity(intensity)
                    }
                }
            }
            if Theme.gimmick == .cursor { Scanlines().opacity(0.5) }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// Settings → Appearance: theme, background, motion and surface.
struct WorkspaceAppearancePane: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var appearance = WorkspaceAppearance()

    private let themeColumns = [GridItem(.adaptive(minimum: 150), spacing: 10)]
    private let backgroundColumns = [GridItem(.adaptive(minimum: 104), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Appearance")
                .font(Theme.display)
                .foregroundStyle(Theme.text)

            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Theme")
                LazyVGrid(columns: themeColumns, alignment: .leading, spacing: 10) {
                    ForEach(AppTheme.allCases) { theme in
                        ThemeSwatch(theme: theme, isSelected: ThemeStore.shared.theme == theme) {
                            ThemeStore.shared.select(theme)
                        }
                    }
                }
                Text(ThemeStore.shared.theme.note)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Background")
                LazyVGrid(columns: backgroundColumns, alignment: .leading, spacing: 10) {
                    ForEach(WorkspaceBackground.allCases) { background in
                        BackgroundThumbnail(appearance: appearance, background: background,
                                            isSelected: appearance.background == background) {
                            appearance.backgroundChoice = background.rawValue
                        }
                    }
                }
                if !appearance.backgroundChoice.isEmpty {
                    Button("Use the theme's own background") { appearance.backgroundChoice = "" }
                        .buttonStyle(.mari(.quiet, size: .small))
                }
            }

            if ThemeStore.shared.theme == .custom {
                customThemeEditor
            }

            VStack(alignment: .leading, spacing: 12) {
                slider("Background strength", value: appearance.$brightness, in: 0.15...1.0)
                    .disabled(appearance.background == .none)
                Toggle("Animate backgrounds and surfaces", isOn: appearance.$motion)
                Toggle("Spectrum colors", isOn: appearance.$spectrum)
                    .disabled(appearance.background == .none)
                    .help("Slowly turns the background's accent colours through the wheel instead of holding the theme's own.")
                slider("Motion speed", value: appearance.$speed, in: 0.20...1.0)
                    .disabled(!appearance.motion || reduceMotion)
                slider("Sidebar opacity", value: appearance.$glassOpacity, in: 0.35...1.0)
                    .disabled(reduceTransparency)
                slider("Surface texture", value: appearance.$dither, in: 0...1.0)
                    .disabled(reduceTransparency)
                if reduceMotion || reduceTransparency {
                    Text("Mari follows your macOS accessibility settings for motion and transparency.")
                        .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            .font(Theme.bodySmall)
            .padding(14)
            .panelStyle()

            Button("Restore defaults") { appearance.reset() }
                .buttonStyle(.mari(.secondary, size: .small))
        }
        .frame(maxWidth: 600, alignment: .leading)
    }

    // MARK: Custom theme

    /// Every well the custom theme owns. Edits apply immediately and persist.
    private var customThemeEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Custom theme")
            Text("The window, panels, type tiers, controls, terminal and the heart mark all derive from these colours.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)],
                      alignment: .leading, spacing: 8) {
                well("Window", \.background)
                well("Panel", \.panel)
                well("Text", \.text)
                well("Accent", \.accent)
                well("Bright accent", \.accentBright)
                well("Ornament", \.ornament)
                well("Second voice", \.secondary)
            }
            slider("Corner radius", value: customRadius, in: 0.2...1.6)
            HStack(spacing: 10) {
                Text("Typeface")
                    .frame(width: 150, alignment: .leading)
                    .accessibilityHidden(true)
                Picker("Typeface", selection: customDesign) {
                    Text("System").tag("default")
                    Text("Serif").tag("serif")
                    Text("Rounded").tag("rounded")
                    Text("Mono").tag("monospaced")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            HStack(spacing: 10) {
                Text("Flourish")
                    .frame(width: 150, alignment: .leading)
                    .accessibilityHidden(true)
                Picker("Flourish", selection: customGimmick) {
                    ForEach(ThemeGimmick.allCases, id: \.self) { gimmick in
                        Text(gimmick.displayName).tag(gimmick.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                Spacer()
                Button("Reset custom theme") {
                    ThemeStore.shared.updateCustom(.defaults)
                }
                .buttonStyle(.mari(.quiet, size: .small))
            }
        }
        .font(Theme.bodySmall)
        .padding(14)
        .panelStyle()
        .frame(maxWidth: 620, alignment: .leading)
    }

    private func well(_ title: String,
                      _ keyPath: WritableKeyPath<CustomThemeSettings, UInt32>) -> some View {
        ColorPicker(title, selection: customColor(keyPath), supportsOpacity: false)
            .font(Theme.caption)
    }

    private func customColor(_ keyPath: WritableKeyPath<CustomThemeSettings, UInt32>) -> Binding<Color> {
        Binding(
            get: { Color(hex: ThemeStore.shared.custom[keyPath: keyPath]) },
            set: { newValue in
                guard let hex = newValue.hexValue else { return }
                var settings = ThemeStore.shared.custom
                settings[keyPath: keyPath] = hex
                ThemeStore.shared.updateCustom(settings)
            })
    }

    private var customRadius: Binding<Double> {
        Binding(
            get: { ThemeStore.shared.custom.radiusScale },
            set: { value in
                var settings = ThemeStore.shared.custom
                settings.radiusScale = value
                ThemeStore.shared.updateCustom(settings)
            })
    }

    private var customDesign: Binding<String> {
        Binding(
            get: { ThemeStore.shared.custom.design },
            set: { value in
                var settings = ThemeStore.shared.custom
                settings.design = value
                ThemeStore.shared.updateCustom(settings)
            })
    }

    private var customGimmick: Binding<String> {
        Binding(
            get: { ThemeStore.shared.custom.gimmick },
            set: { value in
                var settings = ThemeStore.shared.custom
                settings.gimmick = value
                ThemeStore.shared.updateCustom(settings)
            })
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title)
                .frame(width: 150, alignment: .leading)
                .accessibilityHidden(true)
            Slider(value: value, in: range)
                .labelsHidden()
                .accessibilityLabel(title)
            Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                .font(Theme.numeric)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 40, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }
}

/// A theme shown in its own colours and face, whatever theme is active.
private struct ThemeSwatch: View {
    let theme: AppTheme
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        // The custom swatch previews the user's own wells, not the placeholder defaults.
        let palette = theme == .custom ? ThemeStore.shared.custom.palette : theme.palette
        let radius = 10 * palette.radiusScale
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(palette.lights, id: \.self) { light in
                        Circle().fill(Color(hex: light)).frame(width: 7, height: 7)
                    }
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color(hex: palette.accentBright))
                    }
                }
                Text(theme.name)
                    .font(palette.displayFace.map { .custom($0, size: 19) } ?? .system(size: 19))
                    .foregroundStyle(Color(hex: palette.text))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                HStack(spacing: 0) {
                    ForEach([palette.accent, palette.secondary, palette.panelRaised, palette.backgroundDeep], id: \.self) { hex in
                        Rectangle().fill(Color(hex: hex)).frame(height: 5)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 2.5 * palette.radiusScale))
            }
            .padding(10)
            .background(Color(hex: palette.background), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color(hex: palette.accent).opacity(isSelected ? 0.9 : 0), lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(theme.name) theme")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(theme.note)
    }
}

private struct BackgroundThumbnail: View {
    let appearance: WorkspaceAppearance
    let background: WorkspaceBackground
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                // Thumbnails stay still until hovered: fifteen live shaders would cost more than they show.
                WorkspaceBackdrop(appearance: appearance, override: background, preview: hovering)
                    .frame(height: 62)
                    .clipShape(Theme.rowShape)
                    .overlay(Theme.rowShape.strokeBorder(Theme.accent.opacity(isSelected ? 0.9 : 0), lineWidth: 1.5))
                Text(background.name)
                    .font(Theme.caption)
                    .foregroundStyle(isSelected ? Theme.text : Theme.textSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(background.name) background")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
