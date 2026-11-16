// Renders the Mari app icon set (heart + wave mark) into App/Assets.xcassets.
// Usage: swift scripts/assets/render-icon.swift <repo-root>
// Geometry mirrors MariHeartGeometry in App/Theme.swift (32-unit box).
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let set = root.appendingPathComponent("App/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func render(px: Int) -> Data {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let n = CGFloat(px)
    // Flip to top-left origin so path coordinates match SwiftUI.
    ctx.translateBy(x: 0, y: n); ctx.scaleBy(x: 1, y: -1)
    // macOS icon grid: 824/1024 rounded square, radius ~185/1024.
    let inset = n * 100 / 1024, side = n - inset * 2
    let tile = CGPath(roundedRect: CGRect(x: inset, y: inset, width: side, height: side),
                      cornerWidth: side * 0.225, cornerHeight: side * 0.225, transform: nil)
    ctx.saveGState(); ctx.addPath(tile); ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: [color(0x1D1930), color(0x0B0A14)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: n / 2, y: inset), end: CGPoint(x: n / 2, y: n - inset), options: [])
    ctx.restoreGState()
    ctx.addPath(tile); ctx.setStrokeColor(color(0xA99FE8, 0.22)); ctx.setLineWidth(max(1, n / 512)); ctx.strokePath()

    // Mark: 32-unit box scaled to ~56% of the tile, centered.
    let s = side * 0.56 / 32
    let ox = (n - 32 * s) / 2, oy = (n - 32 * s) / 2 + s * 0.6
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
    let heart = CGMutablePath()
    heart.move(to: p(16, 27.5))
    heart.addCurve(to: p(3.5, 11.5), control1: p(10, 22.5), control2: p(3.5, 17.5))
    heart.addCurve(to: p(16, 8.5), control1: p(3.5, 4.5), control2: p(13, 3.5))
    heart.addCurve(to: p(28.5, 11.5), control1: p(19, 3.5), control2: p(28.5, 4.5))
    heart.addCurve(to: p(16, 27.5), control1: p(28.5, 17.5), control2: p(22, 22.5))
    heart.closeSubpath()
    let wave = CGMutablePath()
    wave.move(to: p(8, 17))
    wave.addCurve(to: p(13, 17), control1: p(9.7, 14.8), control2: p(11.3, 14.8))
    wave.addCurve(to: p(19, 17), control1: p(14.8, 19.4), control2: p(17.2, 19.4))
    wave.addCurve(to: p(24, 17), control1: p(20.7, 14.8), control2: p(22.3, 14.8))
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setLineWidth(1.7 * s)
    ctx.addPath(heart); ctx.setStrokeColor(color(0xECE9F6)); ctx.strokePath()
    ctx.addPath(wave); ctx.setStrokeColor(color(0xB4A5ED)); ctx.strokePath()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try render(px: pt * scale).write(to: set.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: set.appendingPathComponent("Contents.json"))
try #"{"info":{"version":1,"author":"xcode"}}"#.data(using: .utf8)!
    .write(to: set.deletingLastPathComponent().appendingPathComponent("Contents.json"))
print("Wrote \(images.count) icons to \(set.path)")
