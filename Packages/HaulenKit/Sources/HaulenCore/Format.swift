import Foundation

/// Sizes and speeds use decimal units, as Finder does.
public enum Format {
    private static let units = ["B", "KB", "MB", "GB", "TB", "PB"]

    public static func bytes(_ value: Int64) -> String {
        var amount = Double(max(0, value)), unit = 0
        while amount >= 999.5, unit < units.count - 1 { amount /= 1000; unit += 1 }
        let digits = unit == 0 || amount >= 100 ? 0 : (amount >= 10 ? 1 : 2)
        var text = String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), amount)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return "\(text) \(units[unit])"
    }

    public static func speed(_ bytesPerSecond: Int64) -> String { bytes(bytesPerSecond) + "/s" }

    /// 1:02:03, or 2:03 when under an hour.
    public static func duration(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    public static func percent(_ fraction: Double) -> String {
        let value = min(max(fraction, 0), 1) * 100
        // 99.96 must not read as finished.
        return value >= 100 ? "100%" : String(format: "%.1f%%", locale: Locale(identifier: "en_US_POSIX"), min(value, 99.9))
    }

    public static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60 % 24, minutes % 60) }
}

extension String {
    /// Paths are stored with a tilde, so settings never contain the user's name.
    public var abbreviatedPath: String { (self as NSString).abbreviatingWithTildeInPath }
    public var expandedPath: String { (self as NSString).expandingTildeInPath }

    /// A single path component that is safe to create.
    public var safeFileName: String {
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        var name = components(separatedBy: bad).joined(separator: "_").trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        while name.utf8.count > 240 { name.removeLast() }
        return name
    }
}
