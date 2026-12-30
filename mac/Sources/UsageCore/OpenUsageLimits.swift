import Foundation

public struct LiveLimit: Identifiable, Equatable, Sendable {
    public struct Window: Equatable, Sendable {
        public var used: Double
        public var resetsAt: Date?
        public var duration: TimeInterval?
    }
    public var id: String
    public var name: String
    public var plan: String?
    public var fetchedAt: Date?
    public var isStale: Bool
    public var session: Window?
    public var weekly: Window?
}

/// Reads limits through the command inside OpenUsage.app, which prints its cache and touches no credential.
public enum OpenUsageLimits {
    static let tool = "/Applications/OpenUsage.app/Contents/Helpers/openusage"
    public static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: tool) }

    public static func read(now: Date = Date()) -> [LiveLimit] {
        guard isInstalled, let result = Command.run(tool, ["claude"], timeout: 10) else { return [] }
        return parse(Data(result.output.utf8), now: now)
    }

    static func parse(_ data: Data, now: Date) -> [LiveLimit] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (root["schema"] as? String)?.hasPrefix("openusage.limits.v2") == true,
              let providers = root["providers"] as? [String: [String: Any]] else { return [] }
        return providers.compactMap { id, value in
            let resources = value["resources"] as? [String: [String: Any]] ?? [:]
            let limit = LiveLimit(id: id,
                                  name: (value["displayName"] as? String ?? id).replacingOccurrences(of: "Claude · ", with: ""),
                                  plan: value["plan"] as? String, fetchedAt: date(value["fetchedAt"]),
                                  isStale: value["stale"] as? Bool ?? true,
                                  session: window(resources["session"], fetched: date(value["fetchedAt"]), now: now),
                                  weekly: window(resources["weekly"], fetched: date(value["fetchedAt"]), now: now))
            return limit.session == nil && limit.weekly == nil ? nil : limit
        }.sorted { $0.name < $1.name }
    }

    /// A window that has reset since the reading says nothing about now, so it is dropped.
    private static func window(_ value: [String: Any]?, fetched: Date?, now: Date) -> LiveLimit.Window? {
        guard let value, let used = (value["used"] as? NSNumber)?.doubleValue else { return nil }
        let resets = date(value["resetsAt"]), duration = (value["windowSeconds"] as? NSNumber)?.doubleValue
        let ends = resets ?? fetched.flatMap { f in duration.map { f.addingTimeInterval($0) } }
        if let ends, ends <= now { return nil }
        return .init(used: used, resetsAt: resets, duration: duration)
    }

    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return TranscriptParser.epoch(text).map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }
}
