import Foundation
import Security

/// The vendors' own command-line tools. They sign in, keep and renew the credentials;
/// this app only names a separate folder per account and reads what they print.
public enum OfficialTool: Sendable {
    case claude, codex

    var team: String { self == .claude ? "Q6L2SF6YDW" : "2DC432GLL2" }
    var folderVariable: String { self == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME" }

    static func candidates(_ tool: OfficialTool, home: String) -> [String] {
        let files = FileManager.default
        func children(_ folder: String) -> [String] {
            ((try? files.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }
                .sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { folder + "/" + $0 }
        }
        switch tool {
        case .codex:
            return ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "/Applications/Codex.app/Contents/Resources/codex",
                    "/opt/homebrew/bin/codex", home + "/.local/bin/codex"]
        case .claude:
            // Claude Desktop keeps its copy of Claude Code in each profile.
            var found: [String] = []
            for profile in children(home + "/Library/Application Support") where (profile as NSString).lastPathComponent.hasPrefix("Claude") {
                for version in children(profile + "/claude-code") {
                    found.append(version + "/claude.app/Contents/MacOS/claude")
                    found += children(version).map { $0 + "/claude.app/Contents/MacOS/claude" }
                }
                found += children(profile + "/claude-code-fixed").map { $0 + "/claude.app/Contents/MacOS/claude" }
            }
            return [home + "/.local/bin/claude", "/opt/homebrew/bin/claude"] + found
        }
    }

    /// The first copy that is really signed by the vendor.
    public func locate(home: String = NSHomeDirectory()) -> String? {
        Self.candidates(self, home: home).first { FileManager.default.isExecutableFile(atPath: $0) && Self.isSigned($0, team: team) }
    }

    static func isSigned(_ path: String, team: String) -> Bool {
        var code: SecStaticCode?, requirement: SecRequirement?
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath() as CFURL
        let rule = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"" as CFString
        guard SecStaticCodeCreateWithPath(url, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule, [], &requirement) == errSecSuccess else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess
    }
}

/// Runs a tool for one account. Nothing from this app's environment reaches it except what is listed here,
/// so a key exported in a shell cannot stand in for the account.
struct ToolSession: Sendable {
    var path: String
    var folder: String
    var variable: String

    private func process(_ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: folder)
        process.environment = [variable: folder, "HOME": NSHomeDirectory(), "USER": NSUserName(), "LANG": "en_US.UTF-8",
                               "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "DISABLE_AUTOUPDATER": "1"]
        return process
    }

    func run(_ arguments: [String], timeout: TimeInterval, started: ((Process) -> Void)? = nil) -> Command.Result? {
        Command.run(process(arguments), timeout: timeout, mergesErrors: false, started: started)
    }

    /// Sends JSON lines and returns the first answer that `match` accepts, then ends the tool.
    func ask(_ arguments: [String], send lines: [[String: Any]], timeout: TimeInterval, match: @escaping ([String: Any]) -> Bool) -> [String: Any]? {
        let process = process(arguments), input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Writing to a tool that has already quit must fail, not end this app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard (try? process.run()) != nil else { return nil }
        let timer = DispatchWorkItem { process.stop() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        defer {
            timer.cancel()
            try? input.fileHandleForWriting.close()
            process.stop()
            process.waitUntilExit()
        }
        for line in lines {
            guard let data = try? JSONSerialization.data(withJSONObject: line),
                  (try? input.fileHandleForWriting.write(contentsOf: data + Data([0x0A]))) != nil else { return nil }
        }
        var buffer = Data()
        while true {
            let data = output.fileHandleForReading.availableData
            if data.isEmpty { return nil }
            buffer.append(data)
            while let end = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<end]
                buffer = Data(buffer[(end + 1)...])
                if let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], match(object) { return object }
            }
        }
    }
}
