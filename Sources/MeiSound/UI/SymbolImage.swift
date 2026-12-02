import AppKit
import SwiftUI

/// SF Symbols have different widths (airpods vs. display vs. speaker.slash), which makes
/// icons jump and text start at different x positions. These helpers draw a symbol centered
/// in a fixed-size box so everything that follows lines up.
enum SymbolImage {
    static func fixed(_ symbol: String, box: NSSize, pointSize: CGFloat,
                      variableValue: Double? = nil, template: Bool = true) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        let raw: NSImage?
        if let v = variableValue {
            raw = NSImage(systemSymbolName: symbol, variableValue: v, accessibilityDescription: nil)
        } else {
            raw = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        let base = raw?.withSymbolConfiguration(config) ?? NSImage()
        let img = NSImage(size: box, flipped: false) { rect in
            let s = base.size
            guard s.width > 0, s.height > 0 else { return true }
            let scale = min(1, rect.width / s.width, rect.height / s.height)
            let w = s.width * scale, h = s.height * scale
            base.draw(in: NSRect(x: (rect.width - w) / 2, y: (rect.height - h) / 2, width: w, height: h))
            return true
        }
        img.isTemplate = template
        img.accessibilityDescription = symbol
        return img
    }

    /// Icon for menu items in the device pickers.
    static func menuItem(_ symbol: String) -> Image {
        Image(nsImage: fixed(symbol, box: NSSize(width: 20, height: 16), pointSize: 13))
    }
}

/// Icon + name with the icon in a fixed-width column, so names line up.
struct AlignedLabel: View {
    let title: String
    let symbol: String
    var iconWidth: CGFloat = 22
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: iconWidth, alignment: .center)
            Text(title)
        }
    }
}
