import Foundation
import UsageCore

/// `ClaudeManager --json` prints the same totals as the panel. Works on a copy of the ledger, never on the real one.
enum Report {
    static func print() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-manager-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let ledger = folder.appendingPathComponent("defter.plist")
        try? FileManager.default.copyItem(at: UsageEngine.defaultLedgerURL(), to: ledger)
        let reading = await UsageEngine(ledgerURL: ledger).scan()
        var output: [String: [String: Tokens]] = [:]
        // Read by the app itself every few minutes, so this does not connect to the server.
        let host = UserDefaults.standard.string(forKey: "serverHost") ?? UserDefaults(suiteName: "com.x13.claude-manager.menubar")?.string(forKey: "serverHost")
        let server = host.flatMap { (try? ServerArchive.load())?.hosts[$0] }
        for period in Period.allCases {
            output[period.rawValue] = reading.summary.accounts[period] ?? [:]
            guard let server else { continue }
            output[period.rawValue]?[ServerHistory.workersID] = server.workers(period)
            output[period.rawValue]?[ServerHistory.apiID] = server.api(period)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(output) { Swift.print(String(decoding: data, as: UTF8.self)) }
    }
}
