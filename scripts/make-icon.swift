// Draws the symbol layer of MeiSound's Icon Composer document, Resources/AppIcon.icon.
// Usage: swift scripts/make-icon.swift [Resources/AppIcon.icon]
//
// The symbol is a speaker with three waves in the blue → purple → red gradient used by the other
// Mei apps. The background is the document's own fill (icon.json): light, with a dark version,
// so macOS can render every "Icon & widget style" (Default, Dark, Clear, Tinted) itself.
// The build compiles the document with actool (see build-app.sh).
import AppKit

let doc = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.icon"
let assets = URL(fileURLWithPath: doc).appendingPathComponent("Assets")
try? FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)

func srgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// A 1024 × 1024 layer (the canvas is the icon's tile; macOS adds the shape and margins).
func save(_ name: String, _ draw: () -> Void) throws {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB) else { return }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: assets.appendingPathComponent(name))
}

try save("symbol.png") {
    // Speaker: rounded box + cone with rounded corners, then three waves, merged into one shape.
    var shape: CGPath = CGPath(roundedRect: CGRect(x: 0, y: -62, width: 76, height: 124), cornerWidth: 24, cornerHeight: 24, transform: nil)
    let cone = CGMutablePath()
    cone.move(to: CGPoint(x: 64, y: -62))
    cone.addLine(to: CGPoint(x: 190, y: -150))
    cone.addLine(to: CGPoint(x: 190, y: 150))
    cone.addLine(to: CGPoint(x: 64, y: 62))
    cone.closeSubpath()
    shape = shape.union(cone).union(cone.copy(strokingWithWidth: 20, lineCap: .round, lineJoin: .round, miterLimit: 10))
    for r: CGFloat in [84, 168, 252] {
        let arc = CGMutablePath()
        arc.addArc(center: CGPoint(x: 200, y: 0), radius: r, startAngle: -52 * .pi / 180, endAngle: 52 * .pi / 180, clockwise: false)
        shape = shape.union(arc.copy(strokingWithWidth: 52, lineCap: .round, lineJoin: .round, miterLimit: 10))
    }
    // 68% of the tile's height, centred.
    let b = shape.boundingBoxOfPath, s = 1024 * 0.68 / b.height
    var t = CGAffineTransform(translationX: 512 - b.midX * s, y: 512 - b.midY * s).scaledBy(x: s, y: s)
    let path = NSBezierPath(cgPath: shape.copy(using: &t)!)
    path.addClip()
    NSGradient(colorsAndLocations: (srgb(0x5794F7), 0), (srgb(0xAF75B0), 0.5), (srgb(0xF9585F), 1))!
        .draw(from: NSPoint(x: path.bounds.minX - 8, y: 0), to: NSPoint(x: path.bounds.maxX + 8, y: 0),
              options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
}
print("Wrote \(assets.path)")
