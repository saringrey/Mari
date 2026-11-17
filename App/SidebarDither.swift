import SwiftUI

/// The left sidebar's surface: the theme's deep colour under a slow, downward-drifting
/// ordered dither. The field lifts and brightens under the pointer, so the sidebar
/// answers the mouse without any row having to change.
struct SidebarDither: View {
    let appearance: WorkspaceAppearance
    var pointer: CGPoint?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @State private var startedAt = Date.now

    /// One dithered block. Smaller reads as grain, larger as a pattern.
    private let cell: CGFloat = 4

    private static let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]

    private var animates: Bool {
        appearance.motion && !reduceMotion && scenePhase == .active
    }

    var body: some View {
        // 12 fps: the field drifts slowly enough that more frames bought nothing but heat.
        TimelineView(.animation(minimumInterval: 1.0 / 12, paused: !animates)) { context in
            Canvas { canvas, size in
                let time = animates ? context.date.timeIntervalSince(startedAt) : 0
                draw(&canvas, size: size, time: time)
            }
        }
        .background(opacityBackground)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var opacityBackground: Color {
        let opacity = reduceTransparency ? 1 : max(0.35, appearance.glassOpacity)
        return Theme.backgroundDeep.opacity(opacity)
    }

    private func draw(_ canvas: inout GraphicsContext, size: CGSize, time: Double) {
        let strength = reduceTransparency ? 0 : appearance.dither
        guard strength > 0.01 else { return }

        let cell = self.cell
        let cols = Int(ceil(size.width / cell)) + 1
        let rows = Int(ceil(size.height / cell)) + 1
        // Points per second, then measured in dither blocks. Deliberately slow.
        let scroll = time * 8.0 * Double(appearance.speed) / Double(cell)
        let accent = Theme.accentBright
        let ornament = Theme.ornament

        for row in 0..<rows {
            let worldRow = Double(row) - scroll
            let cellRow = floor(worldRow)
            for col in 0..<cols {
                let grain = noise(col, Int(cellRow))
                // A broad current so the fall has eddies instead of uniform static.
                let current = 0.5 + 0.5 * sin(Double(col) * 0.11 + worldRow * 0.075 + time * 0.14)
                var field = grain * 0.55 + current * 0.45

                var near = 0.0
                if let pointer {
                    let dx = Double(col) * Double(cell) + Double(cell) / 2 - Double(pointer.x)
                    let dy = Double(row) * Double(cell) + Double(cell) / 2 - Double(pointer.y)
                    let distance = (dx * dx + dy * dy).squareRoot()
                    near = max(0, 1 - distance / 150)
                    field += near * 0.30
                }

                // Cubing the field keeps most blocks dark; the lit ones read as grain.
                let lit = field * field * field
                let threshold = Self.bayer[(col & 3) + ((row & 3) << 2)] / 16.0
                guard lit > threshold else { continue }

                let alpha = (0.075 + 0.14 * current + 0.22 * near) * (0.45 + strength)
                let rect = CGRect(x: Double(col) * Double(cell),
                                  y: Double(row) * Double(cell),
                                  width: Double(cell) - 0.6,
                                  height: Double(cell) - 0.6)
                let colour = near > 0.12 ? ornament : accent
                canvas.fill(Path(roundedRect: rect, cornerRadius: 1),
                            with: .color(colour.opacity(alpha)))
            }
        }
    }

    /// Stable value in 0…1 for a column and a world row.
    private func noise(_ col: Int, _ row: Int) -> Double {
        let value = sin(Double(col) * 127.1 + Double(row) * 311.7) * 43758.5453
        return value - value.rounded(.down)
    }
}