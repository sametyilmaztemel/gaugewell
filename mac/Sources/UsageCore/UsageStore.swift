import Foundation

public struct Reading: Sendable {
    public var summary: Summary
    public var profiles: [Profile]
    public var scannedAt: Date
    public var error: String?
}

/// Scans on its own queue. Only new bytes are read after the first run.
public actor UsageEngine {
    private let projects: String
    private let ledgerURL: URL
    private let reader: ProfileReader
    private var ledger: Ledger?
    private var lastSave = Date.distantPast
    private var unsaved = false

    public init(home: String = NSHomeDirectory(), ledgerURL: URL? = nil) {
        projects = home + "/.claude/projects"
        reader = ProfileReader(support: home + "/Library/Application Support")
        self.ledgerURL = ledgerURL ?? Self.defaultLedgerURL(home: home)
    }

    public static func defaultLedgerURL(home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: home + "/Library/Application Support/ClaudeManager/defter.plist")
    }

    public func scan(now: Date = Date()) -> Reading {
        var ledger: Ledger
        do { ledger = try self.ledger ?? Ledger.load(from: ledgerURL) }
        catch {
            // `self.ledger` stays nil, so nothing is saved and the next scan tries again.
            return Reading(summary: Summary(), profiles: reader.profiles(), scannedAt: now,
                           error: "Geçmiş okunamadı, üzerine yazılmadı: \(error.localizedDescription)")
        }
        // Release the stored copy so that the edits below do not copy the whole ledger.
        self.ledger = nil
        let profiles = reader.profiles()
        if reader.updateOwners(&ledger.owners, profiles: profiles) { unsaved = true }

        var work: [(path: String, from: UInt64, tail: UInt64?)] = []
        for (path, size) in transcripts() {
            let known = ledger.files[path]
            if size > known?.offset ?? 0 { work.append((path, known?.offset ?? 0, known?.tail)) }
            else if size < known?.offset ?? 0 { work.append((path, 0, nil)) }
        }
        let chunks = Self.parse(work.map { (projects + "/" + $0.path, $0.from, $0.tail) })
        for (item, chunk) in zip(work, chunks) {
            guard let chunk, chunk.offset != ledger.files[item.path]?.offset else { continue }
            ledger.add(chunk, to: item.path)
            unsaved = true
        }

        var failure: String?
        if unsaved, now.timeIntervalSince(lastSave) > 300 || !FileManager.default.fileExists(atPath: ledgerURL.path) {
            do { try ledger.save(to: ledgerURL); lastSave = now; unsaved = false }
            catch { failure = "Geçmiş kaydedilemedi: \(error.localizedDescription)" }
        }
        if !FileManager.default.fileExists(atPath: projects) { failure = "Claude kayıtları bulunamadı: \(projects)" }
        let summary = Summary.make(ledger: ledger, now: now)
        self.ledger = ledger
        return Reading(summary: summary, profiles: profiles, scannedAt: now, error: failure)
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

    private static func parse(_ work: [(String, UInt64, UInt64?)]) -> [ParsedChunk?] {
        guard !work.isEmpty else { return [] }
        var results = [ParsedChunk?](repeating: nil, count: work.count)
        let lock = NSLock()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        for (index, item) in work.enumerated() {
            queue.addOperation {
                let chunk = TranscriptParser.parse(path: item.0, from: item.1, tail: item.2)
                lock.lock(); results[index] = chunk; lock.unlock()
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        return results
    }
}
