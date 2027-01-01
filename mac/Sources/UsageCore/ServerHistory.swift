import Foundation

/// What the workers and the API key on a server used, per day. Kept on the Mac because the server forgets after a month.
/// Holds counts, models and account emails, no credential and no conversation text.
public struct ServerHistory: Codable, Equatable, Sendable {
    /// Account, then day ("2027-01-01"), then model.
    var workers: [String: [String: [String: [Int]]]] = [:]
    var api: [String: [String: [Int]]] = [:]
    var apiCost: [String: Double] = [:]
    public init() {}

    public var hasAPI: Bool { !api.isEmpty }
    /// Days only grow. A smaller count means that the server has dropped part of an old day, so the larger one stays.
    public mutating func merge(_ status: ServerStatus) {
        guard let days = status.days else { return }
        for (account, fresh) in days.workers { Self.merge(fresh, into: &workers[account, default: [:]]) }
        // The newest price wins, but not for a day of which the server has dropped a part.
        for (day, cost) in status.apiCost ?? [:] where Self.sum(days.api[day] ?? [:]).total >= Self.sum(api[day] ?? [:]).total { apiCost[day] = cost }
        Self.merge(days.api, into: &api)
    }

    private static func merge(_ fresh: [String: [String: [Int]]], into known: inout [String: [String: [Int]]]) {
        for (day, models) in fresh {
            for (model, counts) in models where counts.count == 5 && counts.allSatisfy({ $0 >= 0 }) {
                let old = known[day]?[model] ?? []
                if ServerStatus.tokens(counts).total >= ServerStatus.tokens(old).total { known[day, default: [:]][model] = counts }
            }
        }
    }

    public func workers(_ period: Period, now: Date = Date(), calendar: Calendar = .current) -> Tokens {
        workers.values.reduce(into: Tokens()) { $0 += Self.sum($1, period, now, calendar) }
    }

    public func api(_ period: Period, now: Date = Date(), calendar: Calendar = .current) -> Tokens { Self.sum(api, period, now, calendar) }

    /// Largest first.
    public func apiModels(_ period: Period, now: Date = Date(), calendar: Calendar = .current) -> [(name: String, tokens: Tokens)] {
        var models: [String: Tokens] = [:]
        for (_, used) in Self.days(api, period, now, calendar) {
            for (model, counts) in used { models[model, default: Tokens()] += ServerStatus.tokens(counts) }
        }
        return models.map { ($0.key, $0.value) }.sorted { ($0.1.total, $1.0) > ($1.1.total, $0.0) }
    }

    public func cost(_ period: Period, now: Date = Date(), calendar: Calendar = .current) -> Double {
        Self.days(apiCost, period, now, calendar).reduce(0) { $0 + $1.1 }
    }

    /// Dollars on the day that starts at `day`.
    public func cost(on day: Date, calendar: Calendar = .current) -> Double {
        apiCost.reduce(0) { $0 + (Self.date($1.key, calendar) == day ? $1.value : 0) }
    }

    /// The server's part of the chart, as two accounts of their own.
    public func chart(now: Date = Date(), calendar: Calendar = .current, days count: Int = ChartRange.longest) -> [DayUsage] {
        let today = calendar.startOfDay(for: now)
        guard let first = calendar.date(byAdding: .day, value: 1 - count, to: today) else { return [] }
        func rows(_ days: [String: [String: [Int]]], _ account: String) -> [DayUsage] {
            days.compactMap { key, models in
                guard let day = Self.date(key, calendar), day >= first, day <= today else { return nil }
                return DayUsage(day: day, account: account, tokens: Self.sum(models))
            }
        }
        var total: [Date: Tokens] = [:]
        for days in workers.values { for row in rows(days, Self.workersID) { total[row.day, default: Tokens()] += row.tokens } }
        return (total.map { DayUsage(day: $0.key, account: Self.workersID, tokens: $0.value) } + rows(api, Self.apiID))
            .filter { $0.tokens.total > 0 }.sorted { ($0.day, $0.account) < ($1.day, $1.account) }
    }

    /// Not emails, so they cannot collide with an account.
    public static let workersID = "server:workers", apiID = "server:api"

    private static func sum(_ models: [String: [Int]]) -> Tokens { models.values.reduce(into: Tokens()) { $0 += ServerStatus.tokens($1) } }

    private static func sum(_ values: [String: [String: [Int]]], _ period: Period, _ now: Date, _ calendar: Calendar) -> Tokens {
        days(values, period, now, calendar).reduce(into: Tokens()) { $0 += sum($1.1) }
    }

    private static func days<Value>(_ values: [String: Value], _ period: Period, _ now: Date, _ calendar: Calendar) -> [(String, Value)] {
        let start = period.start(now: now, calendar: calendar)
        return values.filter { date($0.key, calendar).map { $0 >= start } ?? false }.map { ($0.key, $0.value) }
    }

    /// The day as the Mac's calendar starts it.
    static func date(_ day: String, _ calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])).map(calendar.startOfDay)
    }
}

/// The history of every server that was ever entered, in one file.
public struct ServerArchive: Codable, Sendable {
    public var hosts: [String: ServerHistory] = [:]
    public init() {}

    public static func defaultURL(home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: home + "/Library/Application Support/ClaudeManager/sunucu.json")
    }

    /// A file that cannot be read is moved aside, never overwritten.
    public static func load(from url: URL = defaultURL()) throws -> ServerArchive {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return ServerArchive() }
        if let archive = try? JSONDecoder().decode(ServerArchive.self, from: data) { return archive }
        try FileManager.default.moveItem(at: url, to: url.deletingPathExtension().appendingPathExtension("okunamadi-\(Int(Date().timeIntervalSince1970)).json"))
        return ServerArchive()
    }

    public func save(to url: URL = defaultURL()) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// The API credit the user read in the Claude Console. Anthropic offers no request for it, so the rest is counted down from here.
public struct APICredit: Codable, Equatable, Sendable {
    public var amount: Double
    public var enteredAt: Date
    /// The server's day at that moment, and what had been spent on it.
    var day: String
    var costThen: Double

    /// Nil when the answer does not say what was spent until now.
    public init?(amount: Double, enteredAt: Date = Date(), status: ServerStatus, history: ServerHistory) {
        guard status.countsTowardTotal, status.apiRead == true, let day = status.today else { return nil }
        self.amount = amount; self.enteredAt = enteredAt; self.day = day
        costThen = history.apiCost[day] ?? 0
    }

    /// Earlier days are left out, so a price that the server learns later does not take old use off again.
    public func left(_ history: ServerHistory) -> Double {
        amount - history.apiCost.reduce(0) { $0 + ($1.key > day ? $1.value : $1.key == day ? max($1.value - costThen, 0) : 0) }
    }

    /// Accepts "125.50", "125,50" and "$1,250.50".
    public static func amount(in text: String) -> Double? {
        var digits = text.filter { !$0.isWhitespace && $0 != "$" }
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "." || $0 == ",") }) else { return nil }
        if let last = digits.lastIndex(where: { $0 == "." || $0 == "," }) {
            let decimals = digits.distance(from: last, to: digits.endIndex) - 1
            let marks = digits.filter { $0 == "." || $0 == "," }
            // Three digits after the only kind of mark separate thousands: "1,250".
            let isGrouping = decimals == 3 && Set(marks).count == 1 && !digits.hasPrefix("0")
            let whole = digits[..<last].filter(\.isNumber), rest = digits[digits.index(after: last)...]
            digits = isGrouping ? whole + rest : whole + "." + rest
        }
        return Double(digits)
    }
}
