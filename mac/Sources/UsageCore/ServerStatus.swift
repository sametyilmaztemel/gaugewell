import Foundation

/// The team accounts on a server, as `ekip-ozet` prints them there. Contains no credential and no conversation text.
public struct ServerStatus: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        var id: String, title: String, used: Double, resetsAt: String?, seconds: Double
    }
    public struct Usage: Codable, Equatable, Sendable {
        var total: [Int]
        var roles: [String: [Int]]
        var models: [String: [Int]]
    }
    public struct Account: Codable, Equatable, Identifiable, Sendable {
        public var slot: Int
        public var isLead: Bool
        /// Pays per use with an API key, so it has no limits. Missing in answers of an older `ekip-ozet`.
        var usesKey: Bool?
        /// Dollars per period, worked out on the server from the lead's own tokens.
        var cost: [String: Double]?
        public var email: String
        public var needsLogin: Bool
        public var limitsRead: Bool
        public var windows: [Window]
        public var loginEnds: Double?
        public var running: Int
        var usage: [String: Usage]
        public var id: Int { slot }
        public var paysPerUse: Bool { usesKey == true }
        public func dollars(_ period: Period) -> Double { cost?[period.serverKey] ?? 0 }

        public func tokens(_ period: Period) -> Tokens { ServerStatus.tokens(usage[period.serverKey]?.total) }
        /// Largest first. Work whose contract names no role is left out when it is the only entry.
        public func roles(_ period: Period) -> [(name: String, tokens: Tokens)] { ServerStatus.sorted(usage[period.serverKey]?.roles) }
        public func models(_ period: Period) -> [(name: String, tokens: Tokens)] { ServerStatus.sorted(usage[period.serverKey]?.models) }

        public func limits(readAt: Date) -> LimitReading {
            LimitReading(windows: windows.map {
                .init(id: $0.id, title: $0.title, window: UsageWindow(
                    used: $0.used, resetsAt: $0.resetsAt.flatMap { ISO8601DateFormatter().date(from: $0.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)) },
                    duration: $0.seconds))
            }, readAt: readAt)
        }

        /// Whole days until the sign-in ends, once that is a week away or less.
        public func daysOfLogin(now: Date = Date()) -> Int? {
            guard let loginEnds else { return nil }
            let days = Int(((loginEnds - now.timeIntervalSince1970) / 86_400).rounded(.down))
            return days <= 7 ? max(days, 0) : nil
        }
    }

    public var version: Int
    public var generatedAt: Double
    public var workers: Int
    public var workerLimit: Int
    public var paused: Bool
    public var accounts: [Account]
    /// Tokens per day, which the Mac keeps and adds to its total. Missing in answers of an older `ekip-ozet`, like the ones below.
    var days: Days?
    /// Dollars per day, spent with the API key.
    var apiCost: [String: Double]?
    /// Models used with the API key whose price the server does not know.
    public var unpriced: [String]?
    /// False when the API use could not be read just now, so the figures are older.
    public var apiRead: Bool?
    /// The server's current day.
    public var today: String?
    public var countsTowardTotal: Bool { days != nil }

    public struct Days: Codable, Equatable, Sendable {
        /// Account, then day, then model.
        var workers: [String: [String: [String: [Int]]]]
        var api: [String: [String: [Int]]]
    }
    public var readAt: Date { Date(timeIntervalSince1970: generatedAt) }

    static func tokens(_ counts: [Int]?) -> Tokens {
        guard let counts, counts.count == 5 else { return Tokens() }
        return Tokens(input: counts[0], output: counts[1], cacheRead: counts[2], cacheWrite: counts[3], messages: counts[4])
    }

    static func sorted(_ groups: [String: [Int]]?) -> [(name: String, tokens: Tokens)] {
        (groups ?? [:]).map { ($0.key, tokens($0.value)) }.sorted { ($0.1.total, $1.0) > ($1.1.total, $0.0) }
    }

    static func parse(_ text: String) throws -> ServerStatus {
        guard let status = try? JSONDecoder().decode(ServerStatus.self, from: Data(text.utf8)), status.version == 1 else {
            throw AccountError(message: "The server answered in a form this version cannot read")
        }
        return status
    }

    /// An SSH host as it is written in `~/.ssh/config`. Anything that ssh could take for an option is refused.
    public static func isValidHost(_ host: String) -> Bool {
        host.range(of: #"^[A-Za-z0-9][A-Za-z0-9._@-]*$"#, options: .regularExpression) != nil
    }

    /// Blocks the calling thread. Uses the user's own SSH set-up and never asks for a password.
    public static func read(host: String) throws -> ServerStatus {
        guard isValidHost(host) else { throw AccountError(message: "This is not an SSH host name: \(host)") }
        let result = Command.run("/usr/bin/ssh", ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=15", "--", host, "~/.local/bin/ekip-ozet"],
                                 timeout: 75, separatesErrors: true)
        guard let result else { throw AccountError(message: "\(host) did not answer") }
        // ssh itself uses 255. Anything else came from the command on the server.
        if result.status == 255 { throw AccountError(message: "Could not reach \(host). Is Tailscale on?") }
        guard result.status == 0 else { throw AccountError(message: "The summary command failed on \(host) (\(result.status))") }
        return try parse(result.output)
    }
}

extension Period {
    /// The server keeps a month of history.
    var serverKey: String {
        switch self {
        case .today: "today"
        case .week: "week"
        case .month, .all: "month"
        }
    }
}
