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
        for period in Period.allCases { output[period.rawValue] = reading.summary.accounts[period] ?? [:] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(output) { Swift.print(String(decoding: data, as: UTF8.self)) }
    }
}
