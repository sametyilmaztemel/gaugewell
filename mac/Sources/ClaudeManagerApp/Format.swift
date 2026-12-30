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

    /// Time left, in the largest unit: "3 gün", "2 sa", "40 dk".
    static func until(_ date: Date) -> String {
        let minutes = max(Int(date.timeIntervalSinceNow / 60), 0)
        if minutes >= 2880 { return "\(minutes / 1440) gün" }
        return minutes >= 60 ? "\(minutes / 60) sa" : "\(minutes) dk"
    }

    static func amount(_ value: Double, _ unit: String) -> String {
        if unit.count == 3, Locale.commonISOCurrencyCodes.contains(unit.uppercased()) {
            return value.formatted(.currency(code: unit.uppercased()).locale(locale))
        }
        let names = ["credits": "kredi", "requests": "istek", "resets": "sıfırlama", "minutes": "dk", "hours": "sa", "count": "", "searches": "arama"]
        let name = names[unit] ?? unit
        return number(value, digits: 2) + (name.isEmpty ? "" : " " + name)
    }

    /// OpenUsage resource keys. One it adds later shows under its own key.
    static func resource(_ id: String) -> String {
        ["session": "5 saat", "daily": "Gün", "weekly": "Hafta", "monthly": "Ay", "credits": "Kredi", "balance": "Bakiye",
         "extraUsage": "Ek kullanım", "rateLimitResets": "Sıfırlama hakkı", "totalUsage": "Toplam", "keyLimit": "Anahtar",
         "premiumCredits": "Premium", "requests": "İstek", "webSearches": "Web arama",
         "geminiSession": "Gemini 5s", "geminiWeekly": "Gemini hf", "nonGeminiSession": "Diğer 5s", "nonGeminiWeekly": "Diğer hf",
         "argonWeekly": "Argon hf", "sparkWeekly": "Spark hf"][id] ?? id
    }

    static func model(_ id: String) -> String {
        id.replacingOccurrences(of: "claude-", with: "")
    }

    static let palette: [Color] = [.orange, .blue, .green, .purple, .pink, .teal, .yellow, .indigo]
}
