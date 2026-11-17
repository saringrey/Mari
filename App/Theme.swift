import SwiftUI
import AppKit

/// Mari design system. Every value comes from the selected theme's palette (see Themes.swift),
/// so a theme owns its whole colour language, display face and corner proportions.
/// Depth comes from surface steps, not from outlines: panes carry no borders.
@MainActor
enum Theme {
    private static var palette: ThemePalette { ThemeStore.shared.palette }
    private static func color(_ hex: UInt32) -> Color { Color(hex: hex) }

    // Surfaces, darkest to lightest.
    static var background: Color { color(palette.background) }
    static var backgroundDeep: Color { color(palette.backgroundDeep) }
    static var panel: Color { color(palette.panel) }
    static var panelRaised: Color { color(palette.panelRaised) }

    // Type, three tiers on one hue. Tertiary is the lightest that still passes AA (4.5:1).
    static var text: Color { color(palette.text) }
    static var textSecondary: Color { color(palette.text).opacity(0.68) }
    static var textTertiary: Color { color(palette.text).opacity(0.50) }
    /// Label colour on an accent fill.
    static var onAccent: Color { color(palette.onAccent) }

    // One accent per theme. `secondary` belongs to shaders and flourishes only.
    static var accent: Color { color(palette.accent) }
    static var accentHover: Color { color(palette.accentHover) }
    static var accentBright: Color { color(palette.accentBright) }
    static var secondary: Color { color(palette.secondary) }
    static var eyebrow: Color { color(palette.eyebrow) }
    static var ornament: Color { color(palette.ornament) }

    // Translucent fills and the few lines that remain (fields, menus, focus).
    static var glassFill: Color { color(palette.tint).opacity(0.055) }
    static var glassBorder: Color { color(palette.line).opacity(0.16) }
    static var hairline: Color { color(palette.line).opacity(0.09) }
    static var hoverFill: Color { color(palette.tint).opacity(0.05) }
    static var selectedFill: Color { color(palette.accent).opacity(0.14) }
    static var chipFill: Color { color(palette.tint).opacity(0.08) }
    static var chipBorder: Color { color(palette.line).opacity(0.10) }

    static var success: Color { color(palette.success) }
    static var warning: Color { color(palette.warning) }
    static var danger: Color { color(palette.danger) }

    static var trafficLights: [Color] { palette.lights.map(color) }
    static var gimmick: ThemeGimmick { palette.gimmick }
    static var ansi: [UInt32] { palette.ansi }
    static var hex: ThemePalette { palette }

    // Display face is the theme's; UI is SF Pro; code and figures are SF Mono.
    static func displayFont(size: CGFloat) -> Font {
        if let face = palette.displayFace { return .custom(face, size: size) }
        return .system(size: size, weight: palette.displayWeight, design: palette.displayDesign)
    }
    static var display: Font { displayFont(size: 24) }
    static var displayLarge: Font { displayFont(size: 38) }
    static let body = Font.system(.body, design: .default)
    static let bodySmall = Font.system(.callout, design: .default)
    static let caption = Font.system(.caption, design: .default)
    static let mono = Font.system(.body, design: .monospaced)
    static let monoSmall = Font.system(.caption, design: .monospaced)
    /// Figures, monospaced so columns of numbers line up.
    static let numeric = Font.system(.caption, design: .monospaced)

    // Geometry, scaled by the theme: nested shapes step down so inner corners sit inside outer ones.
    private static var scale: CGFloat { palette.radiusScale }
    static var rowRadius: CGFloat { 7 * scale }
    static var controlRadius: CGFloat { 9 * scale }
    static var buttonRadius: CGFloat { 9 * scale }
    static var cardRadius: CGFloat { 12 * scale }
    static var bubbleRadius: CGFloat { 15 * scale }
    static let pillRadius: CGFloat = 999

    // Spacing, on a 4pt grid.
    static let contentInset: CGFloat = 16
    static let panelInset: CGFloat = 12
    /// Longest comfortable line of running text.
    static let readingWidth: CGFloat = 720

    // Motion is short on purpose: state changes should feel immediate.
    static let quick = Animation.easeOut(duration: 0.10)
    static let settle = Animation.spring(response: 0.22, dampingFraction: 0.9)

    static var controlShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
    }
    static var rowShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
    }
    static var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
    }
    /// Small buttons. A pill in soft themes, a near-square in sharp ones.
    static var pill: RoundedRectangle {
        RoundedRectangle(cornerRadius: scale < 0.7 ? 5 * scale : 999, style: .continuous)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

/// Raised surface with a hairline edge. The lighter fill does the separating; the
/// border is only there to keep the edge crisp.
struct PanelBackground: ViewModifier {
    var raised = false
    func body(content: Content) -> some View {
        content
            .background(raised ? Theme.panelRaised : Theme.panel, in: Theme.cardShape)
            .clipShape(Theme.cardShape)
    }
}

extension View {
    func panelStyle(raised: Bool = false) -> some View {
        modifier(PanelBackground(raised: raised))
    }
}

/// Section label: sentence case, one step quieter than body text.
struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.eyebrow)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Plain one-pixel rule for separating sections. The heart divider is ornament and
/// appears once per surface; everything else uses this.
struct Hairline: View {
    var vertical = false
    var body: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .accessibilityHidden(true)
    }
}

// MARK: - Buttons

/// The app's buttons: one filled primary per view, glass secondaries, and text-only
/// quiet ones. All respond to hover and press, and dim when disabled.
struct MariButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet, danger }
    enum Size { case small, regular }
    var kind: Kind = .primary
    var size: Size = .regular

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, kind: kind, size: size)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        let size: Size
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font((size == .small ? Theme.caption : Theme.bodySmall).weight(.semibold))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .padding(.horizontal, size == .small ? 12 : 16)
                .padding(.vertical, size == .small ? 6 : 9)
                .background(fill, in: Theme.pill)
                .overlay(Theme.pill.strokeBorder(border, lineWidth: 1))
                .contentShape(Theme.pill)
                .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.42)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
                .animation(Theme.quick, value: configuration.isPressed)
        }

        private var active: Bool { hovering && isEnabled }

        private var foreground: Color {
            switch kind {
            case .primary: return Theme.onAccent
            case .secondary: return active ? Theme.text : Theme.text.opacity(0.86)
            case .quiet: return active ? Theme.text : Theme.textSecondary
            case .danger: return Theme.danger
            }
        }

        private var fill: Color {
            switch kind {
            case .primary: return active ? Theme.accentHover : Theme.accent
            case .secondary: return active ? Theme.selectedFill : Theme.chipFill
            case .quiet: return active ? Theme.hoverFill : .clear
            case .danger: return Theme.danger.opacity(active ? 0.16 : 0.10)
            }
        }

        private var border: Color {
            switch kind {
            case .primary: return .clear
            case .secondary: return .clear
            case .quiet: return .clear
            case .danger: return .clear
            }
        }
    }
}

extension ButtonStyle where Self == MariButtonStyle {
    static func mari(_ kind: MariButtonStyle.Kind = .primary, size: MariButtonStyle.Size = .regular) -> MariButtonStyle {
        MariButtonStyle(kind: kind, size: size)
    }
}

/// Square icon-only button: no chrome until hovered or active.
struct IconButton: View {
    let systemName: String
    let label: String
    var isActive = false
    var size: CGFloat = 28
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(isActive || hovering ? Theme.text : Theme.textSecondary)
                .frame(width: size, height: size)
                .background(isActive ? Theme.selectedFill : (hovering ? Theme.hoverFill : .clear), in: Theme.rowShape)
                .contentShape(Theme.rowShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .accessibilityLabel(label)
        .help(label)
    }
}

// MARK: - Rows and fields

/// List-row background: clear at rest, a faint lift on hover, a firmer one when selected.
struct RowHighlight: ViewModifier {
    var selected = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(selected ? Theme.selectedFill : (hovering ? Theme.hoverFill : .clear), in: Theme.rowShape)
            .contentShape(Theme.rowShape)
            .onHover { hovering = $0 }
            .animation(Theme.quick, value: hovering)
    }
}

/// Glass well for text fields and menu buttons. The edge turns blue while focused.
struct FieldBackground: ViewModifier {
    var focused = false
    var radius: CGFloat = Theme.controlRadius
    @State private var hovering = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(hovering || focused ? Theme.selectedFill : Theme.glassFill, in: shape)
            .overlay(shape.strokeBorder(focused ? Theme.accentBright.opacity(0.7) : Theme.glassBorder, lineWidth: 1))
            .contentShape(shape)
            .onHover { hovering = $0 }
            .animation(Theme.quick, value: hovering)
            .animation(Theme.quick, value: focused)
    }
}

/// Fades scrolling content into the surface at the edges of its viewport.
/// Drawn as two small gradients on top; a mask would force the whole scroll view
/// through an offscreen pass on every frame.
struct ScrollEdgeFade: ViewModifier {
    var surface: Color = Theme.background
    var top: CGFloat = 14
    var bottom: CGFloat = 14

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                LinearGradient(colors: [surface, surface.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: top)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [surface.opacity(0), surface], startPoint: .top, endPoint: .bottom)
                    .frame(height: bottom)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func scrollEdgeFade(on surface: Color = Theme.background, top: CGFloat = 14, bottom: CGFloat = 14) -> some View {
        modifier(ScrollEdgeFade(surface: surface, top: top, bottom: bottom))
    }

    func rowHighlight(selected: Bool = false) -> some View {
        modifier(RowHighlight(selected: selected))
    }

    func fieldStyle(focused: Bool = false, radius: CGFloat = Theme.controlRadius) -> some View {
        modifier(FieldBackground(focused: focused, radius: radius))
    }
}

/// Label on the left, figure on the right, for usage and status readouts.
struct ReadoutRow: View {
    let label: String
    let value: String
    var emphasized = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
            Spacer(minLength: 8)
            Text(value)
                .font(emphasized ? Theme.numeric.weight(.semibold) : Theme.numeric)
                .foregroundStyle(emphasized ? Theme.text : Theme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Soft light behind an empty-state mark, so the centre of an empty pane is not flat.
/// It fills whatever pane it is given and reaches nothing by the edges, so there is no visible rim.
struct HeroGlow: View {
    var body: some View {
        GeometryReader { proxy in
            RadialGradient(
                stops: [
                    .init(color: Theme.accent.opacity(0.085), location: 0),
                    .init(color: Theme.accent.opacity(0.045), location: 0.3),
                    .init(color: Theme.accent.opacity(0.016), location: 0.65),
                    .init(color: .clear, location: 1),
                ],
                center: UnitPoint(x: 0.5, y: 0.42),
                startRadius: 0,
                endRadius: min(proxy.size.width, proxy.size.height) * 0.62
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct StatusDot: View {
    let color: Color
    var pulsing = false
    @State private var glow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
            .shadow(color: color.opacity(glow ? 0.9 : 0.3), radius: glow ? 4 : 1)
            .onAppear {
                guard pulsing, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                    glow = true
                }
            }
    }
}

/// Mari heart mark: a single-stroke heart holding a sea wave ("mari" = seas).
/// Shared geometry lives in `MariHeartGeometry` so the app icon renders the same shape.
enum MariHeartGeometry {
    /// Heart outline in a 32×32 unit box, scaled by `s`.
    static func heart(scale s: CGFloat) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        var path = Path()
        path.move(to: p(16, 27.5))
        path.addCurve(to: p(3.5, 11.5), control1: p(10, 22.5), control2: p(3.5, 17.5))
        path.addCurve(to: p(16, 8.5), control1: p(3.5, 4.5), control2: p(13, 3.5))
        path.addCurve(to: p(28.5, 11.5), control1: p(19, 3.5), control2: p(28.5, 4.5))
        path.addCurve(to: p(16, 27.5), control1: p(28.5, 17.5), control2: p(22, 22.5))
        path.closeSubpath()
        return path
    }

    /// Two-crest wave floating inside the lower half of the heart.
    static func wave(scale s: CGFloat) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        var path = Path()
        path.move(to: p(8, 17))
        path.addCurve(to: p(13, 17), control1: p(9.7, 14.8), control2: p(11.3, 14.8))
        path.addCurve(to: p(19, 17), control1: p(14.8, 19.4), control2: p(17.2, 19.4))
        path.addCurve(to: p(24, 17), control1: p(20.7, 14.8), control2: p(22.3, 14.8))
        return path
    }
}

/// The mark: an open heart holding an M. The M is the monogram; when `wavePhase` is
/// given it drifts on a slow sine, which is the working flourish.
struct MariHeartMark: View {
    var color: Color = Theme.text
    var size: CGFloat = 28
    /// When set, the M drifts vertically at this phase instead of sitting still.
    var wavePhase: Double?

    var body: some View {
        Canvas { context, canvasSize in
            let s = canvasSize.width / 32
            let style = StrokeStyle(lineWidth: 1.6 * s, lineCap: .round, lineJoin: .round)
            context.stroke(MariHeartGeometry.heart(scale: s), with: .color(color), style: style)
            let lift = wavePhase.map { 0.42 * sin($0) } ?? 0
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (y + lift) * s) }
            var monogram = Path()
            monogram.move(to: p(11.7, 19.2))
            monogram.addLine(to: p(13.0, 13.4))
            monogram.addLine(to: p(16.0, 17.3))
            monogram.addLine(to: p(19.0, 13.4))
            monogram.addLine(to: p(20.3, 19.2))
            context.stroke(monogram, with: .color(color),
                           style: StrokeStyle(lineWidth: 1.75 * s, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Shimmer

/// A display title where one word carries a slow travelling highlight.
struct ShimmeringTitle: View {
    let text: String
    var emphasis: String
    var size: CGFloat = 34
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActive

    private var font: Font { Theme.displayFont(size: size) }

    var body: some View {
        // The title is drawn with the emphasised word left clear, and the word is painted
        // only by the moving gradient. Adding light over already-white glyphs (the earlier
        // .plusLighter overlay) saturated to white, so the shimmer could not be seen at all.
        titleText(word: .clear, rest: Theme.text)
            .overlay {
                shimmer
                    .mask(titleText(word: .white, rest: .clear))
                    .shadow(color: Theme.accentBright.opacity(0.45), radius: 10)
                    .allowsHitTesting(false)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isHeader)
    }

    /// The title with the emphasised word in one colour and the rest in another. Both
    /// layers share this, so the word in the mask sits exactly over the gap in the base.
    private func titleText(word: Color, rest: Color) -> Text {
        let pieces = text.components(separatedBy: emphasis)
        var styled = AttributedString()
        for (index, piece) in pieces.enumerated() {
            var part = AttributedString(piece)
            part.foregroundColor = pieces.count > 1 ? rest : word
            styled += part
            if index < pieces.count - 1 {
                var emphasised = AttributedString(emphasis)
                emphasised.foregroundColor = word
                styled += emphasised
            }
        }
        return Text(styled).font(font).tracking(-0.6)
    }

    @ViewBuilder
    private var shimmer: some View {
        if reduceMotion {
            Rectangle().fill(LinearGradient(colors: [Theme.ornament, Theme.accentBright],
                                            startPoint: .leading, endPoint: .trailing))
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: controlActive != .key)) { context in
                GeometryReader { proxy in
                    let width = max(1, proxy.size.width)
                    let period = 4.2
                    let progress = context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: period) / period
                    // The tile is twice the title's width and holds four crests, so a
                    // highlight keeps crossing the word instead of one pass every few seconds.
                    LinearGradient(stops: shimmerStops, startPoint: .leading, endPoint: .trailing)
                        .frame(width: width * 2)
                        .offset(x: -width + CGFloat(progress) * width)
                }
            }
        }
    }

    /// A tinted base with bright travelling crests. The stop at 1.0 repeats the stop at
    /// 0.0, so a whole-tile slide lands exactly where it started and the loop has no seam.
    private var shimmerStops: [Gradient.Stop] {
        // Held well below the title's own white so the word reads as set apart, and each
        // crest visibly brightens it as it passes.
        let base = Theme.ornament.opacity(0.5)
        var stops: [Gradient.Stop] = []
        for index in 0..<4 {
            let origin = Double(index) * 0.25
            stops.append(.init(color: base, location: origin))
            stops.append(.init(color: Theme.accentBright.opacity(0.85), location: origin + 0.06))
            stops.append(.init(color: .white, location: origin + 0.09))
            stops.append(.init(color: Theme.accentBright.opacity(0.85), location: origin + 0.12))
            stops.append(.init(color: base, location: origin + 0.18))
        }
        stops.append(.init(color: base, location: 1.0))
        return stops
    }
}

// MARK: - Colour maths

extension Color {
    /// The colour as 0xRRGGBB, or nil when it cannot be expressed in sRGB.
    var hexValue: UInt32? {
        guard let srgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        let red = UInt32((srgb.redComponent * 255).rounded())
        let green = UInt32((srgb.greenComponent * 255).rounded())
        let blue = UInt32((srgb.blueComponent * 255).rounded())
        return (red << 16) | (green << 8) | blue
    }
}

enum HexColor {
    static func components(_ hex: UInt32) -> (r: Double, g: Double, b: Double) {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    static func make(_ r: Double, _ g: Double, _ b: Double) -> UInt32 {
        func clamp(_ value: Double) -> UInt32 { UInt32(max(0, min(255, (value * 255).rounded()))) }
        return (clamp(r) << 16) | (clamp(g) << 8) | clamp(b)
    }

    /// Moves every channel toward white by `amount` (0…1).
    static func lighten(_ hex: UInt32, _ amount: Double) -> UInt32 {
        let c = components(hex)
        return make(c.r + (1 - c.r) * amount, c.g + (1 - c.g) * amount, c.b + (1 - c.b) * amount)
    }

    /// Moves every channel toward black by `amount` (0…1).
    static func darken(_ hex: UInt32, _ amount: Double) -> UInt32 {
        let c = components(hex)
        return make(c.r * (1 - amount), c.g * (1 - amount), c.b * (1 - amount))
    }

    static func mix(_ a: UInt32, _ b: UInt32, _ amount: Double) -> UInt32 {
        let x = components(a), y = components(b)
        return make(x.r + (y.r - x.r) * amount, x.g + (y.g - x.g) * amount, x.b + (y.b - x.b) * amount)
    }

    /// Rough luminance, used to pick a legible label colour on top of a fill.
    static func luminance(_ hex: UInt32) -> Double {
        let c = components(hex)
        return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
    }

    /// Hue, saturation and brightness in 0…1.
    static func hsb(_ hex: UInt32) -> (h: Double, s: Double, b: Double) {
        let c = components(hex)
        let high = max(c.r, c.g, c.b), low = min(c.r, c.g, c.b)
        let delta = high - low
        var hue = 0.0
        if delta > 0.0001 {
            if high == c.r { hue = ((c.g - c.b) / delta).truncatingRemainder(dividingBy: 6) }
            else if high == c.g { hue = (c.b - c.r) / delta + 2 }
            else { hue = (c.r - c.g) / delta + 4 }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return (hue, high == 0 ? 0 : delta / high, high)
    }

    /// The same colour with its hue turned by `turns` (fractions of a full circle).
    static func rotateHue(_ hex: UInt32, turns: Double) -> UInt32 {
        let c = hsb(hex)
        var hue = (c.h + turns).truncatingRemainder(dividingBy: 1)
        if hue < 0 { hue += 1 }
        let color = NSColor(hue: hue, saturation: c.s, brightness: c.b, alpha: 1)
            .usingColorSpace(.sRGB) ?? .white
        return make(Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
    }
}

/// Small open heart used as the divider's center ornament.
private struct DividerHeart: Shape {
    func path(in rect: CGRect) -> Path {
        MariHeartGeometry.heart(scale: rect.width / 32)
            .offsetBy(dx: rect.minX, dy: rect.minY - rect.height * 0.08)
    }
}

/// Hairline divider: tapered rules, flanking dots and a small open heart at center.
struct DecoDivider: View {
    var body: some View {
        HStack(spacing: 6) {
            Rectangle()
                .fill(LinearGradient(colors: [Theme.ornament.opacity(0), Theme.ornament.opacity(0.4)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(height: 1)
            Circle().fill(Theme.ornament.opacity(0.55)).frame(width: 2.5, height: 2.5)
            DividerHeart()
                .stroke(Theme.ornament.opacity(0.75), style: StrokeStyle(lineWidth: 1.1, lineJoin: .round))
                .frame(width: 11, height: 11)
            Circle().fill(Theme.ornament.opacity(0.55)).frame(width: 2.5, height: 2.5)
            Rectangle()
                .fill(LinearGradient(colors: [Theme.ornament.opacity(0.4), Theme.ornament.opacity(0)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(height: 1)
        }
        .accessibilityHidden(true)
    }
}
