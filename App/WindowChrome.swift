import SwiftUI
import AppKit

/// Finds the window a view lives in and keeps the system's own close/minimise/zoom buttons hidden,
/// so Mari can draw them in the theme's colours.
struct WindowChromeConfigurator: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.onWindow = onWindow
        nsView.hideSystemButtons()
    }

    final class ProbeView: NSView {
        var onWindow: (@MainActor (NSWindow?) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            onWindow?(window)
            guard let window else { return }
            hideSystemButtons()
            // AppKit puts the buttons back after some transitions (full screen, key changes).
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResizeNotification,
                         NSWindow.didExitFullScreenNotification, NSWindow.didEnterFullScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.hideSystemButtons() }
                })
            }
        }

        func hideSystemButtons() {
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window?.standardWindowButton(kind)?.isHidden = true
            }
        }
    }
}

/// Close, minimise and zoom, in the theme's colours. Glyphs appear when the pointer is over the group.
struct TrafficLights: View {
    let window: NSWindow?
    @State private var hovering = false
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        let colors = Theme.trafficLights
        HStack(spacing: 8) {
            light(colors[0], glyph: "xmark", label: "Close window") { window?.performClose(nil) }
            light(colors[1], glyph: "minus", label: "Minimise window") { window?.miniaturize(nil) }
            light(colors[2], glyph: "arrow.up.left.and.arrow.down.right", label: "Enter or leave full screen") {
                if NSEvent.modifierFlags.contains(.option) { window?.zoom(nil) } else { window?.toggleFullScreen(nil) }
            }
        }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Window controls")
    }

    private func light(_ color: Color, glyph: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(activeState == .inactive && !hovering ? Theme.text.opacity(0.18) : color)
                .frame(width: 12, height: 12)
                .overlay {
                    if hovering {
                        Image(systemName: glyph)
                            .font(.system(size: 6.5, weight: .heavy))
                            .foregroundStyle(.black.opacity(0.62))
                    }
                }
                .contentShape(Circle().inset(by: -3))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// A thin strip on a pane edge that resizes it by dragging.
struct PaneResizeHandle: View {
    /// Called with the horizontal movement since the drag began; `ended` marks the last call.
    let onDrag: (_ translation: CGFloat, _ ended: Bool) -> Void
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        Rectangle()
            .fill(dragging || hovering ? Theme.accent.opacity(dragging ? 0.55 : 0.28) : .clear)
            .frame(width: 2)
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        dragging = true
                        onDrag(value.translation.width, false)
                    }
                    .onEnded { value in
                        dragging = false
                        onDrag(value.translation.width, true)
                    }
            )
            .animation(Theme.quick, value: hovering)
            .accessibilityHidden(true)
    }
}

/// A small robot head: the mark for agent sessions. Drawn here because SF Symbols has no robot.
struct RobotGlyph: View {
    var size: CGFloat = 15

    var body: some View {
        Canvas { context, canvasSize in
            let s = canvasSize.width / 16
            let stroke = StrokeStyle(lineWidth: 1.25 * s, lineCap: .round, lineJoin: .round)
            let shading = GraphicsContext.Shading.foreground
            // Antenna
            var antenna = Path()
            antenna.move(to: CGPoint(x: 8 * s, y: 4.2 * s))
            antenna.addLine(to: CGPoint(x: 8 * s, y: 2.4 * s))
            context.stroke(antenna, with: shading, style: stroke)
            context.fill(Path(ellipseIn: CGRect(x: 7.1 * s, y: 0.9 * s, width: 1.8 * s, height: 1.8 * s)), with: shading)
            // Head
            let head = Path(roundedRect: CGRect(x: 2.6 * s, y: 4.2 * s, width: 10.8 * s, height: 8.6 * s),
                            cornerRadius: 2.6 * s, style: .continuous)
            context.stroke(head, with: shading, style: stroke)
            // Ears
            var ears = Path()
            ears.move(to: CGPoint(x: 1.1 * s, y: 7.4 * s)); ears.addLine(to: CGPoint(x: 1.1 * s, y: 9.8 * s))
            ears.move(to: CGPoint(x: 14.9 * s, y: 7.4 * s)); ears.addLine(to: CGPoint(x: 14.9 * s, y: 9.8 * s))
            context.stroke(ears, with: shading, style: stroke)
            // Eyes and mouth
            context.fill(Path(ellipseIn: CGRect(x: 5.0 * s, y: 6.7 * s, width: 1.9 * s, height: 1.9 * s)), with: shading)
            context.fill(Path(ellipseIn: CGRect(x: 9.1 * s, y: 6.7 * s, width: 1.9 * s, height: 1.9 * s)), with: shading)
            var mouth = Path()
            mouth.move(to: CGPoint(x: 6.2 * s, y: 10.6 * s)); mouth.addLine(to: CGPoint(x: 9.8 * s, y: 10.6 * s))
            context.stroke(mouth, with: shading, style: StrokeStyle(lineWidth: 1.1 * s, lineCap: .round))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Easter egg

/// A burst of hearts across the window, set off by clicking the mark five times.
struct HeartStorm: View {
    let startedAt: Date
    static let duration: Double = 4.2

    var body: some View {
        TimelineView(.animation) { context in
            let elapsed = context.date.timeIntervalSince(startedAt)
            Canvas { canvas, size in
                guard elapsed < Self.duration else { return }
                let palette = [Theme.accent, Theme.accentBright, Theme.secondary, Theme.ornament]
                for index in 0..<64 {
                    let a = noise(index, 0), b = noise(index, 1), c = noise(index, 2), d = noise(index, 3)
                    let delay = a * 0.9
                    let t = elapsed - delay
                    guard t > 0 else { continue }
                    // Launched up and outward from the mark in the top-left, then pulled down.
                    let angle = -0.15 - b * 1.25
                    let speed = 380 + c * 620
                    let x = 44 + cos(angle) * speed * t * (0.55 + d * 0.6)
                    let y = 60 + sin(angle) * speed * t + 420 * t * t
                    guard y < size.height + 40, x < size.width + 40 else { continue }
                    let scale = (0.35 + d * 0.75) * min(1, t * 6)
                    let fade = max(0, 1 - max(0, elapsed - (Self.duration - 1.2)) / 1.2)
                    let heart = MariHeartGeometry.heart(scale: scale)
                        .applying(CGAffineTransform(translationX: -16 * scale, y: -16 * scale))
                        .applying(CGAffineTransform(rotationAngle: (b - 0.5) * 1.4 + t * (c - 0.5) * 3))
                        .applying(CGAffineTransform(translationX: x, y: y))
                    canvas.fill(heart, with: .color(palette[index % palette.count].opacity(0.85 * fade)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func noise(_ index: Int, _ channel: Int) -> Double {
        let value = sin(Double(index) * 91.7 + Double(channel) * 213.3) * 43758.5453
        return value - value.rounded(.down)
    }
}

/// The mark in the sidebar header. Click it five times in quick succession for the heart storm.
struct MarkButton: View {
    var size: CGFloat
    /// The M drifts inside the heart while something is working (Tidewater's flourish).
    var isWorking = false
    let onSecret: () -> Void
    @State private var taps: [Date] = []
    @State private var kick = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActive

    var body: some View {
        Button {
            let now = Date()
            taps = (taps + [now]).filter { now.timeIntervalSince($0) < 1.8 }
            if !reduceMotion { kick += 1 }
            if taps.count >= 5 {
                taps = []
                onSecret()
            }
        } label: {
            mark
                .phaseAnimator([0.0, 1.0, 0.0], trigger: kick) { view, phase in
                    view.rotationEffect(.degrees(phase * 11), anchor: .bottom).scaleEffect(1 + phase * 0.07)
                } animation: { _ in .spring(response: 0.16, dampingFraction: 0.45) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mari")
    }

    @ViewBuilder
    private var mark: some View {
        // A white heart with nothing behind it, breathing a slow glow in the theme's accent.
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || controlActive != .key)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let breath = reduceMotion ? 0.4 : 0.5 + 0.5 * sin(time * 1.3)
            heart
                // A very slow breath: enough to feel alive, far too slow to distract.
                .scaleEffect(1 + 0.014 * breath)
                .rotationEffect(.degrees(reduceMotion ? 0 : 0.6 * sin(time * 0.62)))
                .shadow(color: Theme.accent.opacity(0.18 + 0.30 * breath),
                        radius: size * (0.08 + 0.16 * breath))
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var heart: some View {
        if Theme.gimmick == .tide, isWorking, !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: controlActive != .key)) { context in
                MariHeartMark(color: .white, size: size,
                              wavePhase: context.date.timeIntervalSinceReferenceDate * 3.2)
            }
        } else {
            MariHeartMark(color: .white, size: size)
        }
    }
}
