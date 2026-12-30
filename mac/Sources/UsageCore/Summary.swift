import Foundation

public enum Period: String, CaseIterable, Identifiable, Sendable {
    case today, week, month, all
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .today: "Bugün"
        case .week: "7 gün"
        case .month: "30 gün"
        case .all: "Tümü"
        }
    }

    /// Calendar days including today.
    func start(now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .today: return today
        case .week: return calendar.date(byAdding: .day, value: -6, to: today) ?? today
        case .month: return calendar.date(byAdding: .day, value: -29, to: today) ?? today
        case .all: return .distantPast
        }
    }
}

public struct DayUsage: Identifiable, Equatable, Sendable {
    public var day: Date
    public var account: String
    public var tokens: Tokens
    public var id: String { "\(day.timeIntervalSince1970)-\(account)" }
}

public struct Summary: Equatable, Sendable {
    public static let unknown = "?"
    public var accounts: [Period: [String: Tokens]] = [:]
    public var models: [Period: [String: [String: Tokens]]] = [:]
    public var days: [DayUsage] = []
    public var firstEntry: Date?
    public init() {}

    public func total(_ period: Period) -> Tokens {
        (accounts[period] ?? [:]).values.reduce(into: Tokens()) { $0 += $1 }
    }

    static func make(ledger: Ledger, now: Date = Date(), calendar: Calendar = .current, chartDays: Int = 14) -> Summary {
        struct Best { var entry: Entry; var account: String; var created: Double }
        var unique: [UInt64: Best] = [:]
        for (path, record) in ledger.files {
            let owner = owner(of: path, record: record, owners: ledger.owners)
            let account = owner?.account ?? unknown
            let created = owner?.createdAt ?? .infinity
            for entry in record.entries {
                guard var best = unique[entry.id] else {
                    unique[entry.id] = Best(entry: entry, account: account, created: created); continue
                }
                // A fork copies old messages into a new transcript. They belong to the first session.
                if created < best.created { best.account = account; best.created = created }
                if entry.output > best.entry.output { best.entry = entry }
                unique[entry.id] = best
            }
        }
        var summary = Summary()
        let starts = Period.allCases.map { ($0, Int64(max($0.start(now: now, calendar: calendar).timeIntervalSince1970, -1e12))) }
        let today = calendar.startOfDay(for: now)
        let bounds = (0...chartDays).compactMap { calendar.date(byAdding: .day, value: $0 - chartDays + 1, to: today) }
        let edges = bounds.map { Int64($0.timeIntervalSince1970) }
        var chart: [Int: [String: Tokens]] = [:]
        var first = Int64.max
        for best in unique.values {
            let tokens = best.entry.tokens, time = best.entry.time
            let model = ledger.models.indices.contains(Int(best.entry.model)) ? ledger.models[Int(best.entry.model)] : "?"
            first = min(first, time)
            for (period, start) in starts where time >= start {
                summary.accounts[period, default: [:]][best.account, default: Tokens()] += tokens
                summary.models[period, default: [:]][best.account, default: [:]][model, default: Tokens()] += tokens
            }
            if let start = edges.first, time >= start, let next = edges.firstIndex(where: { $0 > time }) {
                chart[next - 1, default: [:]][best.account, default: Tokens()] += tokens
            }
        }
        for index in 0..<max(bounds.count - 1, 0) {
            for (account, tokens) in (chart[index] ?? [:]).sorted(by: { $0.key < $1.key }) {
                summary.days.append(DayUsage(day: bounds[index], account: account, tokens: tokens))
            }
        }
        summary.firstEntry = first == .max ? nil : Date(timeIntervalSince1970: TimeInterval(first))
        return summary
    }

    /// Subagent transcripts carry the parent's session id. Remote ones sit in `ssh-<parent id>/`.
    static func owner(of path: String, record: FileRecord, owners: [String: SessionOwner]) -> SessionOwner? {
        let parts = path.split(separator: "/").map(String.init)
        var candidates = [record.session].compactMap { $0 }
        if let folder = parts.first, folder.hasPrefix("ssh-") { candidates.append(String(folder.dropFirst(4))) }
        if parts.count > 1 { candidates.append((parts[1] as NSString).deletingPathExtension) }
        return candidates.lazy.compactMap { owners[$0] }.first
    }
}
