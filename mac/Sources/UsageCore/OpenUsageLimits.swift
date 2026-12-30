import Foundation

public struct UsageWindow: Equatable, Sendable {
    public var used: Double
    public var resetsAt: Date?
    public var duration: TimeInterval?
    public var remaining: Double { min(max(100 - used, 0), 100) }
}

/// One account of any provider, as OpenUsage last read it.
public struct ProviderAccount: Identifiable, Equatable, Sendable {
    public struct Resource: Identifiable, Equatable, Sendable {
        public enum Value: Equatable, Sendable {
            case window(UsageWindow)
            /// What is left, with the total when the provider reports one.
            case amount(left: Double, of: Double?, unit: String)
            /// Spending without a limit.
            case spent(Double, unit: String)
        }
        public var id: String
        public var value: Value
    }

    public var id: String
    public var name: String
    public var plan: String?
    public var fetchedAt: Date?
    public var isStale: Bool
    public var resources: [Resource]
    public var kind: String { String(id.prefix { $0 != "@" }) }
    public var email: String? { TranscriptParser.address(in: name) }

    public func window(_ id: String) -> UsageWindow? {
        guard case .window(let window)? = resources.first(where: { $0.id == id })?.value else { return nil }
        return window
    }
}

/// Reads limits through the command inside OpenUsage.app. It prints that app's cache and touches no credential,
/// so every provider added there shows up here.
public enum OpenUsage {
    public static let app = "/Applications/OpenUsage.app"
    static let tool = app + "/Contents/Helpers/openusage"
    public static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: tool) }

    public static func read(now: Date = Date()) -> [ProviderAccount] {
        guard isInstalled, let result = Command.run(tool, [], timeout: 10, mergesErrors: false) else { return [] }
        return parse(Data(result.output.utf8), now: now)
    }

    static func parse(_ data: Data, now: Date) -> [ProviderAccount] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (root["schema"] as? String)?.hasPrefix("openusage.limits.v2") == true,
              let providers = root["providers"] as? [String: [String: Any]] else { return [] }
        return providers.map { id, value in
            let fetched = date(value["fetchedAt"])
            let resources = (value["resources"] as? [String: [String: Any]] ?? [:]).compactMap { key, item in
                resource(item, fetched: fetched, now: now).map { ProviderAccount.Resource(id: key, value: $0) }
            }
            return ProviderAccount(id: id, name: value["displayName"] as? String ?? id, plan: value["plan"] as? String,
                                   fetchedAt: fetched, isStale: value["stale"] as? Bool ?? true,
                                   resources: resources.sorted { order($0.id) < order($1.id) })
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    private static func order(_ id: String) -> String {
        let first = ["session", "daily", "weekly", "monthly"]
        return "\(first.firstIndex(of: id) ?? first.count)\(id)"
    }

    private static func resource(_ item: [String: Any], fetched: Date?, now: Date) -> ProviderAccount.Resource.Value? {
        func number(_ key: String) -> Double? { (item[key] as? NSNumber)?.doubleValue }
        let unit = item["unit"] as? String ?? "", limit = number("limit")
        let resets = date(item["resetsAt"]), duration = number("windowSeconds")
        // A window that has reset since the reading says nothing about now.
        let ends = resets ?? fetched.flatMap { f in duration.map { f.addingTimeInterval($0) } }
        if let ends, ends <= now { return nil }
        if let used = number("used") {
            if let limit, limit > 0 {
                if unit == "percent" || duration != nil {
                    return .window(UsageWindow(used: used / limit * 100, resetsAt: resets, duration: duration))
                }
                return .amount(left: number("remaining") ?? limit - used, of: limit, unit: unit)
            }
            return unit == "percent" ? nil : .spent(used, unit: unit)
        }
        return number("available").map { .amount(left: $0, of: limit, unit: unit) }
    }

    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return TranscriptParser.epoch(text).map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }
}

/// What is left of one Claude plan.
public struct AccountLimits: Identifiable, Equatable, Sendable {
    public var id: String
    public var session: UsageWindow?
    public var weekly: UsageWindow?
    public var plan: String?
    public var readAt: Date

    /// One entry per plan: the same email can have a personal plan and a team seat.
    /// Claude's own rare samples count only while OpenUsage has nothing current.
    public static func find(account: String, profiles: [Profile], providers: [ProviderAccount], now: Date = Date()) -> [AccountLimits] {
        let matching = providers.filter { $0.kind == "claude" && $0.email == account }.sorted { $0.id < $1.id }
        func limits(_ provider: ProviderAccount) -> AccountLimits? {
            let session = provider.window("session"), weekly = provider.window("weekly")
            guard let read = provider.fetchedAt, session != nil || weekly != nil else { return nil }
            return AccountLimits(id: provider.id, session: session, weekly: weekly, plan: provider.plan, readAt: read)
        }
        let live = matching.filter { !$0.isStale }.compactMap(limits)
        if !live.isEmpty { return live }
        let old = matching.compactMap(limits)
        let sample = profiles.filter { $0.currentAccount == account }.compactMap(\.limits).max { $0.time < $1.time }
        guard let sample, old.allSatisfy({ $0.readAt < sample.time }) else { return old }
        func window(_ used: Double?, _ duration: TimeInterval, _ known: KeyPath<AccountLimits, UsageWindow?>) -> UsageWindow? {
            guard let used, now.timeIntervalSince(sample.time) < duration else { return nil }
            // The sample has no reset time. An older reading of the same, still running window does.
            return UsageWindow(used: used, resetsAt: old.count == 1 ? old[0][keyPath: known]?.resetsAt : nil, duration: duration)
        }
        let session = window(sample.session, 5 * 3600, \.session), weekly = window(sample.weekly, 7 * 86_400, \.weekly)
        guard session != nil || weekly != nil else { return old }
        return [AccountLimits(id: "claude-desktop", session: session, weekly: weekly, plan: matching.count == 1 ? matching[0].plan : nil, readAt: sample.time)]
    }
}
