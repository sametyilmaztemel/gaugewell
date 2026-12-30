import Foundation

public enum Command {
    public struct Result: Sendable { public var status: Int32; public var output: String }

    /// Blocks the calling thread, so call it away from the main thread.
    public static func run(_ path: String, _ arguments: [String], timeout: TimeInterval, mergesErrors: Bool = true) -> Result? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = mergesErrors ? pipe : FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        return Result(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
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

    public static func running(_ profiles: [Profile]) -> Set<Int> {
        guard let list = Command.run("/bin/ps", ["-axww", "-o", "command="], timeout: 5)?.output else { return [] }
        return running(profiles, processes: list)
    }

    static func running(_ profiles: [Profile], processes: String) -> Set<Int> {
        var found = Set<Int>()
        for line in processes.split(separator: "\n") where line.hasPrefix(app) {
            guard let marker = line.range(of: "--user-data-dir=") else {
                if line == app[...] || line.hasPrefix(app + " ") { found.insert(1) }
                continue
            }
            let rest = line[marker.upperBound...]
            // Longest folder first: "Claude" is a prefix of "Claude-Account2".
            if let match = profiles.sorted(by: { $0.folder.count > $1.folder.count })
                .first(where: { rest == $0.folder[...] || rest.hasPrefix($0.folder + " ") }) { found.insert(match.id) }
        }
        return found
    }
}
