import SwiftUI

/// A Siri-style listening wave: four spectral sine bands inside a soft envelope, with a
/// little chromatic aberration and an additive glow. Native port of the "wave" shader from
/// the React component, drawn in a Canvas so it costs one view instead of a WebGL surface.
struct SiriWaveIndicator: View {
    var width: CGFloat = 96
    var height: CGFloat = 22
    /// 0…1; lets a caller calm the wave down for a compact row.
    var intensity: Double = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 40, paused: reduceMotion)) { context in
            let time = reduceMotion ? 1.4 : context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                draw(in: canvas, size: size, time: time)
            }
        }
        .frame(width: width, height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(in canvas: GraphicsContext, size: CGSize, time: Double) {
        guard size.width > 4, size.height > 4 else { return }
        // Slow spectral breathing, as in the original shader: three overlapping envelopes.
        let low = 0.5 + 0.5 * sin(time * 0.8) * sin(time * 0.37 + 1)
        let mid = 0.5 + 0.5 * sin(time * 1.7 + 2) * sin(time * 0.53)
        let high = 0.5 + 0.5 * sin(time * 2.9 + 4) * sin(time * 0.71 + 2)
        let amplitude = size.height * 0.30 * (1 + 0.12 * low) * intensity
        let aberration = size.height * 0.085 * (1 + 0.35 * mid) * intensity
        let bandWidth = max(1.0, size.height * 0.075)

        let palette: [Color] = [Theme.accentBright, Theme.secondary, Theme.ornament, .white]
        var glow = canvas
        glow.blendMode = .plusLighter
        glow.addFilter(.blur(radius: size.height * 0.16))
        var crisp = canvas
        crisp.blendMode = .plusLighter

        for (index, colour) in palette.enumerated() {
            let spread = Double(index) / Double(palette.count - 1) * 2 - 1
            let phase = time * 2.4 + spread * 0.5
            let frequency = 5.6 + 0.7 * Double(index)
            let path = wavePath(size: size, amplitude: amplitude, frequency: frequency,
                                phase: phase, offset: spread * aberration)
            glow.stroke(path, with: .color(colour.opacity(0.30 + 0.18 * high)),
                        style: StrokeStyle(lineWidth: bandWidth * 2.6, lineCap: .round))
            crisp.stroke(path, with: .color(colour.opacity(0.55 + 0.35 * low)),
                         style: StrokeStyle(lineWidth: bandWidth, lineCap: .round))
        }
    }

    private func wavePath(size: CGSize, amplitude: Double, frequency: Double,
                          phase: Double, offset: Double) -> Path {
        var path = Path()
        let steps = 56
        for step in 0...steps {
            let fraction = Double(step) / Double(steps)
            let normalized = fraction * 2 - 1
            // Cosine-squared envelope keeps the ends pinned to the centre line.
            let envelope = pow(max(0, cos(.pi * 0.5 * min(abs(normalized * 0.92), 1))), 2)
            let y = size.height / 2
                + amplitude * envelope * sin(normalized * frequency + phase)
                + offset
            let point = CGPoint(x: fraction * size.width, y: y)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
