import Foundation

public struct Reading: Sendable {
    public var summary: Summary
    public var profiles: [Profile]
    public var scannedAt: Date
    public var error: String?
    /// Email by account id, as far as known.
    public var emails: [String: String] = [:]
    /// The part of `emails` that Claude Code's settings state outright.
    public var savedEmails: [String: String] = [:]
    /// False when the history could not be read, so that accounts may appear under their ids.
    public var isComplete = true
}

/// Scans on its own queue. Only new bytes are read after the first run.
public actor UsageEngine {
    private struct Work {
        var path: String
        var from: UInt64
        var tail: UInt64?
        var email: String?
    }

    // Scans block their thread, so they stay off Swift's shared pool.
    private let queue = DispatchSerialQueue(label: "com.x13.claude-manager.scan", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let projects: String
    private let home: String
    private let ledgerURL: URL
    private let reader: ProfileReader
    private var ledger: Ledger?
    private var lastSave = Date.distantPast
    private var unsaved = false

    public init(home: String = NSHomeDirectory(), ledgerURL: URL? = nil) {
        projects = home + "/.claude/projects"
        self.home = home
        reader = ProfileReader(support: home + "/Library/Application Support")
        self.ledgerURL = ledgerURL ?? Self.defaultLedgerURL(home: home)
    }

    public static func defaultLedgerURL(home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: home + "/Library/Application Support/ClaudeManager/defter.plist")
    }

    /// `emails` names accounts by id from evidence, `typed` from what the user entered.
    public func scan(emails: [String: String] = [:], typed: [String: String] = [:], now: Date = Date()) -> Reading {
        var ledger: Ledger
        do { ledger = try self.ledger ?? Ledger.load(from: ledgerURL) }
        catch {
            // `self.ledger` stays nil, so nothing is saved and the next scan tries again.
            return Reading(summary: Summary(), profiles: reader.profiles(), scannedAt: now,
                           error: "The history could not be read and was left as it is: \(error.localizedDescription)", isComplete: false)
        }
        // Release the stored copy so that the edits below do not copy the whole ledger.
        self.ledger = nil
        var profiles = reader.profiles()
        if ledger.dropForeignLimits(&profiles, now: now) { unsaved = true }
        if reader.updateOwners(&ledger.owners, profiles: profiles) { unsaved = true }

        var work: [Work] = []
        for (path, size) in transcripts() {
            let known = ledger.files[path]
            if size > known?.offset ?? 0 { work.append(Work(path: path, from: known?.offset ?? 0, tail: known?.tail, email: known?.email)) }
            else if size < known?.offset ?? 0 { work.append(Work(path: path, from: 0)) }
        }
        let chunks = Self.parse(work, in: projects)
        for (item, chunk) in zip(work, chunks) {
            guard let chunk, chunk.offset != ledger.files[item.path]?.offset else { continue }
            ledger.add(chunk, to: item.path)
            unsaved = true
        }

        var failure: String?
        if unsaved, now.timeIntervalSince(lastSave) > 300 || !FileManager.default.fileExists(atPath: ledgerURL.path) {
            do { try ledger.save(to: ledgerURL); lastSave = now; unsaved = false }
            catch { failure = "The history could not be saved: \(error.localizedDescription)" }
        }
        if !FileManager.default.fileExists(atPath: projects) { failure = "No Claude records found: \(projects)" }
        let saved = reader.savedEmails(home: home)
        let accounts = Accounts(ledger: ledger, proven: emails.merging(saved) { _, fresh in fresh }, typed: typed)
        let summary = Summary.make(ledger: ledger, accounts: accounts, now: now)
        for index in profiles.indices { profiles[index].currentAccount = profiles[index].currentAccount.map(accounts.name) }
        self.ledger = ledger
        return Reading(summary: summary, profiles: profiles, scannedAt: now, error: failure, emails: accounts.emails, savedEmails: saved)
    }

    public func flush() {
        guard unsaved, let ledger else { return }
        if (try? ledger.save(to: ledgerURL)) != nil { unsaved = false }
    }

    private func transcripts() -> [(String, UInt64)] {
        // Relative paths come straight from the walker, so symlinks in the root cannot shift them.
        guard let walker = FileManager.default.enumerator(atPath: (projects as NSString).resolvingSymlinksInPath) else { return [] }
        var found: [(String, UInt64)] = []
        while let path = walker.nextObject() as? String {
            guard path.hasSuffix(".jsonl"), let attributes = walker.fileAttributes,
                  attributes[.type] as? FileAttributeType == .typeRegular else { continue }
            found.append((path, (attributes[.size] as? NSNumber)?.uint64Value ?? 0))
        }
        return found
    }

    private static func parse(_ work: [Work], in root: String) -> [ParsedChunk?] {
        guard !work.isEmpty else { return [] }
        var results = [ParsedChunk?](repeating: nil, count: work.count)
        let lock = NSLock()
        var next = 0
        // The calling thread takes part, so this cannot wait for a thread that never comes.
        DispatchQueue.concurrentPerform(iterations: max(2, ProcessInfo.processInfo.activeProcessorCount / 2)) { _ in
            while true {
                lock.lock()
                let index = next
                next += 1
                lock.unlock()
                guard index < work.count else { return }
                let item = work[index]
                let chunk = TranscriptParser.parse(path: root + "/" + item.path, from: item.from, tail: item.tail, email: item.email)
                lock.lock(); results[index] = chunk; lock.unlock()
            }
        }
        return results
    }
}
