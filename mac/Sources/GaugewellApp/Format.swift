import SwiftUI
import UsageCore

enum Format {
    static let locale = Locale(identifier: "en_GB")

    static func tokens(_ count: Int) -> String {
        let value = Double(count)
        // Thresholds sit where rounding would otherwise print "1,000M".
        switch value {
        case ..<1_000: return "\(count)"
        case ..<999_500: return number(value / 1_000, digits: value < 99_950 ? 1 : 0) + "K"
        case ..<999_500_000: return number(value / 1_000_000, digits: value < 99_950_000 ? 1 : 0) + "M"
        default: return number(value / 1_000_000_000, digits: 2) + "B"
        }
    }

    private static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)).locale(locale))
    }

    static func ago(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        return formatter.localizedString(for: min(date, Date()), relativeTo: Date())
    }

    /// Time left, in the largest unit: "3 d", "2 h", "40 min".
    static func until(_ date: Date) -> String {
        let minutes = max(Int(date.timeIntervalSinceNow / 60), 0)
        if minutes >= 2880 { return "\(minutes / 1440) d" }
        return minutes >= 60 ? "\(minutes / 60) h" : "\(minutes) min"
    }

    static func amount(_ value: Double, _ currency: String?) -> String {
        guard let currency else { return number(value, digits: 2) }
        return value.formatted(.currency(code: currency).locale(locale))
    }

    static func dollars(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }

    static func model(_ id: String) -> String {
        id.replacingOccurrences(of: "claude-", with: "")
    }

    static let palette: [Color] = [.orange, .blue, .green, .purple, .pink, .teal, .yellow, .indigo]
}
