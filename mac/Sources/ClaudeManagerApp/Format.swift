import SwiftUI
import UsageCore

enum Format {
    static let locale = Locale(identifier: "tr_TR")

    static func tokens(_ count: Int) -> String {
        let value = Double(count)
        // Thresholds sit where rounding would otherwise print "1.000 Mn".
        switch value {
        case ..<1_000: return "\(count)"
        case ..<999_500: return number(value / 1_000, digits: value < 99_950 ? 1 : 0) + " B"
        case ..<999_500_000: return number(value / 1_000_000, digits: value < 99_950_000 ? 1 : 0) + " Mn"
        default: return number(value / 1_000_000_000, digits: 2) + " Mr"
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

    static func model(_ id: String) -> String {
        id.replacingOccurrences(of: "claude-", with: "")
    }

    static let palette: [Color] = [.orange, .blue, .green, .purple, .pink, .teal, .yellow, .indigo]
}
