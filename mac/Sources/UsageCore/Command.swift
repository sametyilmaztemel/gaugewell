import Foundation

public enum Command {
    public struct Result: Sendable { public var status: Int32; public var output: String }

    /// Blocks the calling thread, so call it away from the main thread.
    public static func run(_ path: String, _ arguments: [String], timeout: TimeInterval, separatesErrors: Bool = false) -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        return run(process, timeout: timeout, mergesErrors: !separatesErrors)
    }

    static func run(_ process: Process, timeout: TimeInterval, mergesErrors: Bool = true, started: ((Process) -> Void)? = nil) -> Result? {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = mergesErrors ? pipe : FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        started?(process)
        let timer = DispatchWorkItem { process.stop() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel() }
        // A child of the tool can hold the pipe open after the tool is gone, so the read has a limit of its own.
        let output = Output(), done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { output.data = pipe.fileHandleForReading.readDataToEndOfFile(); done.signal() }
        guard done.wait(timeout: .now() + timeout + 5) == .success else { return nil }
        process.waitUntilExit()
        return Result(status: process.terminationStatus, output: String(decoding: output.data, as: UTF8.self))
    }

    /// Written before the semaphore is signalled and read only after it.
    private final class Output: @unchecked Sendable { var data = Data() }
}

extension Process {
    /// Asks the process to end, and ends it when it has not after two seconds.
    func stop() {
        guard isRunning else { return }
        terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if self.isRunning { kill(self.processIdentifier, SIGKILL) } }
    }
}

/// The existing `claude-manager` command stays the only code that opens profiles and copies SSH settings.
public enum ManagerCommand {
    public static let path = NSHomeDirectory() + "/.local/bin/claude-manager"
    static let app = "/Applications/Claude.app/Contents/MacOS/Claude"
    public static var isInstalled: Bool { FileManager.default.fileExists(atPath: path) }

    public static func open(_ profile: Int) -> Command.Result? {
        Command.run("/usr/bin/python3", [path, "open", String(profile)], timeout: 30)
    }
    public static func sync() -> Command.Result? {
        Command.run("/usr/bin/python3", [path, "sync"], timeout: 30)
    }

    /// The main process of every open profile.
    public static func instances(_ profiles: [Profile]) -> [Int: Set<pid_t>] {
        guard let list = Command.run("/bin/ps", ["-axww", "-o", "pid=,command="], timeout: 5)?.output else { return [:] }
        return instances(profiles, processes: list)
    }

    static func instances(_ profiles: [Profile], processes: String) -> [Int: Set<pid_t>] {
        // Longest folder first: "Claude" is a prefix of "Claude-Account2".
        let profiles = profiles.sorted { $0.folder.count > $1.folder.count }
        var found: [Int: Set<pid_t>] = [:]
        for line in processes.split(separator: "\n") {
            let parts = line.drop { $0 == " " }.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let pid = pid_t(parts[0]), parts[1] == app[...] || parts[1].hasPrefix(app + " ") else { continue }
            guard let marker = parts[1].range(of: "--user-data-dir=") else { found[1, default: []].insert(pid); continue }
            let folder = parts[1][marker.upperBound...]
            if let match = profiles.first(where: { folder == $0.folder[...] || folder.hasPrefix($0.folder + " ") }) {
                found[match.id, default: []].insert(pid)
            }
        }
        return found
    }

    /// Claude notes its own version and process in the profile. A note left by an earlier process does not count.
    public static func runningVersion(_ profile: Profile, pids: Set<pid_t>) -> String? {
        guard let note = ProfileReader.object(profile.folder + "/mark-updaterRunningInstance"),
              let pid = (note["pid"] as? NSNumber)?.int32Value, pids.contains(pid) else { return nil }
        return note["appVersion"] as? String
    }
}
