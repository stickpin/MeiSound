// Renders the MeiSound app icon into an .iconset folder.
// Usage: swift scripts/make-icon.swift <output.iconset> [preview-256.png] [full-1024.png]
//
// Mei icon language: scripts/icon-base.png is the MeiRadio icon with its symbol removed (same
// tile, background and "MEI" text, pixel for pixel). This script draws MeiSound's symbol, a
// speaker with three waves, onto it in MeiRadio's blue → red gradient, in the box MeiRadio's
// bars use, then scales it to every icon size.
import AppKit

let args = CommandLine.arguments
let out = args.count > 1 ? args[1] : "AppIcon.iconset"
let scriptDir = URL(fileURLWithPath: args[0]).deletingLastPathComponent()
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

guard let base = NSImage(contentsOf: scriptDir.appendingPathComponent("icon-base.png")) else {
    fatalError("icon-base.png not found next to make-icon.swift")
}

func srgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

// MeiRadio's symbol, measured in its 1024 px icon (y up): box x 258…765, y 325…744,
// rounded strokes ~52 px wide, horizontal gradient #5794F7 (x 284) → #AF75B0 (x 512) → #F9585F (x 740).
let symbolBox = CGRect(x: 258, y: 325, width: 507, height: 419)
let stroke: CGFloat = 52

/// Speaker + three waves as one filled path (shapes merged, so one gradient covers them),
/// laid out in its own units, then fitted to the box.
func symbolPath() -> NSBezierPath {
    // Speaker: rounded box + cone, with rounded corners like MeiRadio's bars.
    var shape: CGPath = CGPath(roundedRect: CGRect(x: 0, y: -62, width: 76, height: 124),
                               cornerWidth: 24, cornerHeight: 24, transform: nil)
    let cone = CGMutablePath()
    cone.move(to: CGPoint(x: 64, y: -62))
    cone.addLine(to: CGPoint(x: 190, y: -150))
    cone.addLine(to: CGPoint(x: 190, y: 150))
    cone.addLine(to: CGPoint(x: 64, y: 62))
    cone.closeSubpath()
    shape = shape.union(cone)
    shape = shape.union(cone.copy(strokingWithWidth: 20, lineCap: .round, lineJoin: .round, miterLimit: 10))
    // Waves.
    for r: CGFloat in [84, 168, 252] {
        let arc = CGMutablePath()
        arc.addArc(center: CGPoint(x: 200, y: 0), radius: r, startAngle: -52 * .pi / 180,
                   endAngle: 52 * .pi / 180, clockwise: false)
        shape = shape.union(arc.copy(strokingWithWidth: stroke, lineCap: .round, lineJoin: .round, miterLimit: 10))
    }
    // Fit: same height and centre as MeiRadio's bars.
    let b = shape.boundingBoxOfPath
    let s = symbolBox.height / b.height
    var t = CGAffineTransform(translationX: symbolBox.midX - b.midX * s, y: symbolBox.midY - b.midY * s).scaledBy(x: s, y: s)
    return NSBezierPath(cgPath: shape.copy(using: &t)!)
}

func drawIcon() {
    base.draw(in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    let path = symbolPath()
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    NSGradient(colorsAndLocations: (srgb(0x5794F7), 0), (srgb(0xAF75B0), 0.5), (srgb(0xF9585F), 1))!
        .draw(from: NSPoint(x: 284, y: 0), to: NSPoint(x: 740, y: 0),
              options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
    NSGraphicsContext.restoreGraphicsState()
}

func render(_ px: Int) -> Data? {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)?
                .retagging(with: .sRGB),
          let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high
    let scale = CGFloat(px) / 1024
    ctx.cgContext.scaleBy(x: scale, y: scale)
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = size * scale
        let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
        if let data = render(px) { try data.write(to: URL(fileURLWithPath: out).appendingPathComponent(name)) }
    }
}
if args.count > 2, let data = render(256) { try data.write(to: URL(fileURLWithPath: args[2])) }
if args.count > 3, let data = render(1024) { try data.write(to: URL(fileURLWithPath: args[3])) }
print("Wrote \(out)")
