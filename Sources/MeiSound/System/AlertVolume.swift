import Foundation

/// Alert (system sounds) volume has no public Core Audio property, so use the same
/// Standard Additions command System Settings relies on. Values are 0...1.
enum AlertVolume {
    static func get() -> Float {
        var err: NSDictionary?
        let script = NSAppleScript(source: "alert volume of (get volume settings)")
        let result = script?.executeAndReturnError(&err)
        guard let v = result?.int32Value else { return 1 }
        return Float(v) / 100
    }

    static func set(_ v: Float) {
        let pct = Int(max(0, min(1, v)) * 100)
        var err: NSDictionary?
        NSAppleScript(source: "set volume alert volume \(pct)")?.executeAndReturnError(&err)
    }
}
