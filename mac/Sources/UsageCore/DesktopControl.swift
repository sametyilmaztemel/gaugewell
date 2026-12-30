import AppKit

/// Closes, reopens and updates Claude Desktop profiles. All profiles run the same app, so a downloaded update
/// is installed only once every one of them has closed. Nothing is ever forced to quit.
public struct DesktopControl: Sendable {
    public enum Stage: Equatable, Sendable { case closing, installing, reopening }
    public enum Outcome: Equatable, Sendable {
        case done
        /// These did not close, for example because Claude asked something. The others were opened again.
        case stillOpen([Int])
        case notInstalled
        /// Other profiles are open than the user agreed to close. Nothing was closed.
        case changed
    }
    public struct Result: Equatable, Sendable {
        public var outcome: Outcome
        /// Closed here and could not be opened again.
        public var unopened: [Int] = []
    }

    var instances: @Sendable () -> [Int: Set<pid_t>]
    var quit: @Sendable (pid_t) -> Void
    var installed: @Sendable () -> String?
    var open: @Sendable (Int) -> Bool
    var pause: @Sendable (TimeInterval) async -> Void

    init(instances: @escaping @Sendable () -> [Int: Set<pid_t>], quit: @escaping @Sendable (pid_t) -> Void,
         installed: @escaping @Sendable () -> String?, open: @escaping @Sendable (Int) -> Bool,
         pause: @escaping @Sendable (TimeInterval) async -> Void) {
        self.instances = instances; self.quit = quit; self.installed = installed; self.open = open; self.pause = pause
    }

    public init(profiles: [Profile]) {
        self.init(instances: { ManagerCommand.instances(profiles) },
                  // The same request as Cmd+Q: Claude saves its state and may refuse.
                  quit: { NSRunningApplication(processIdentifier: $0)?.terminate() },
                  installed: { PendingUpdate.installed() },
                  open: { ManagerCommand.open($0)?.status == 0 },
                  pause: { try? await Task.sleep(for: .seconds($0)) })
    }

    /// Returns the profiles that are still open after a minute.
    public func close(_ profiles: Set<Int>) async -> [Int] {
        let targets = instances().filter { profiles.contains($0.key) }
        for pid in targets.values.joined() { quit(pid) }
        return await remaining(targets)
    }

    /// Closes one profile and opens it again, which is enough when the new version is already installed.
    public func restart(_ profile: Int, report: @Sendable (Stage) async -> Void) async -> Result {
        await report(.closing)
        let open = await close([profile])
        guard open.isEmpty else { return Result(outcome: .stillOpen(open)) }
        await report(.reopening)
        return Result(outcome: .done, unopened: await reopen([profile]))
    }

    /// `agreed` are the profiles the user was told about. Closes every open profile, waits until Claude's installer has put `version` in place, then opens them again.
    public func update(to version: String, agreed: Set<Int>, report: @Sendable (Stage) async -> Void) async -> Result {
        await report(.closing)
        let before = instances()
        guard agreed.isSuperset(of: before.keys) else { return Result(outcome: .changed) }
        for pid in before.values.joined() { quit(pid) }
        let open = await remaining(before)
        guard open.isEmpty else {
            return Result(outcome: .stillOpen(open), unopened: await reopen(before.keys.filter { !open.contains($0) }))
        }
        await report(.installing)
        let isInstalled = await wait(180) { installed().map { $0.compare(version, options: .numeric) != .orderedAscending } ?? false }
        await report(.reopening)
        // The installer starts the main profile itself. Opening it at the same moment would start it twice.
        if isInstalled { _ = await wait(15) { instances()[1] != nil } }
        return Result(outcome: isInstalled ? .done : .notInstalled, unopened: await reopen(Array(before.keys)))
    }

    /// Compares processes, not profiles: the installer may start the main profile again at once.
    private func remaining(_ targets: [Int: Set<pid_t>]) async -> [Int] {
        func left() -> [Int] {
            let now = Set(instances().values.joined())
            return targets.filter { !$0.value.isDisjoint(with: now) }.keys.sorted()
        }
        _ = await wait(60) { left().isEmpty }
        return left()
    }

    /// Returns the ones that did not open.
    private func reopen(_ profiles: [Int]) async -> [Int] {
        var failed: [Int] = []
        for profile in profiles.sorted() where instances()[profile] == nil {
            if !open(profile) { failed.append(profile) }
            await pause(2)
        }
        return failed
    }

    private func wait(_ limit: TimeInterval, until ready: () -> Bool) async -> Bool {
        var waited: TimeInterval = 0
        while !ready() {
            guard waited < limit else { return false }
            await pause(1)
            waited += 1
        }
        return true
    }
}

/// The newest Claude Desktop, from the address its own updater downloads from. Asked only when the user checks.
public enum LatestRelease {
    static let address = URL(string: "https://downloads.claude.ai/releases/darwin/universal/RELEASES.json")!

    public static func version() async throws -> String {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let version = parse(data) else { throw AccountError(message: "Could not look up the latest version") }
        return version
    }

    static func parse(_ data: Data) -> String? {
        let version = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["currentRelease"] as? String
        return version.flatMap { $0.range(of: #"^\d+(\.\d+)+$"#, options: .regularExpression) != nil ? $0 : nil }
    }
}
