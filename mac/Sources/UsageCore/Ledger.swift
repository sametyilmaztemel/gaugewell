import Foundation

/// What was read from each transcript. Kept after Claude deletes a transcript, so history survives.
struct FileRecord: Codable {
    var offset: UInt64
    var session: String?
    var raw: Data
    /// Hash of the bytes just before `offset`. A mismatch means the transcript was rewritten.
    var tail: UInt64?
    /// The account signed in when reading stopped.
    var email: String?

    var entries: [Entry] {
        get {
            let count = raw.count / MemoryLayout<Entry>.stride
            guard count > 0 else { return [] }
            return [Entry](unsafeUninitializedCapacity: count) { buffer, used in
                raw.copyBytes(to: UnsafeMutableRawBufferPointer(buffer), count: count * MemoryLayout<Entry>.stride)
                used = count
            }
        }
        set { raw = newValue.withUnsafeBytes { Data($0) } }
    }
}

struct Ledger: Codable {
    static let currentVersion = 3
    var version = Ledger.currentVersion
    var models: [String] = []
    var emails: [String]? = []
    var files: [String: FileRecord] = [:]
    var owners: [String: SessionOwner] = [:]
    /// The account each profile was last seen with, and since when.
    var signIns: [Int: SignIn]? = [:]

    struct SignIn: Codable { var account: String; var since: Date }

    /// A limit reading made before the profile changed accounts belongs to the previous one.
    mutating func dropForeignLimits(_ profiles: inout [Profile], now: Date) -> Bool {
        var known = signIns ?? [:], changed = false
        for index in profiles.indices {
            guard let account = profiles[index].currentAccount else { profiles[index].limits = nil; continue }
            if known[profiles[index].id]?.account != account {
                known[profiles[index].id] = SignIn(account: account, since: known[profiles[index].id] == nil ? .distantPast : now)
                changed = true
            }
            if let time = profiles[index].limits?.time, let since = known[profiles[index].id]?.since, time < since { profiles[index].limits = nil }
        }
        signIns = known
        return changed
    }

    /// Throws rather than starting empty when history exists but cannot be read, so it is never overwritten.
    static func load(from url: URL) throws -> Ledger {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Ledger() }
        guard var ledger = try? PropertyListDecoder().decode(Ledger.self, from: data),
              ledger.version <= currentVersion else {
            let kept = url.deletingPathExtension().appendingPathExtension("okunamadi-\(Int(Date().timeIntervalSince1970)).plist")
            try FileManager.default.moveItem(at: url, to: kept)
            return Ledger()
        }
        if ledger.version < currentVersion {
            // Version 1 had no emails and version 2 guessed some. Read what is still on disk again, keep the rest.
            ledger.emails = []
            for (path, var record) in ledger.files {
                record.entries = record.entries.map { var entry = $0; entry.email = 0; return entry }
                record.offset = 0
                record.tail = nil
                record.email = nil
                ledger.files[path] = record
            }
            ledger.version = currentVersion
        }
        return ledger
    }

    func save(to url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    mutating func modelIndex(_ name: String) -> Int32 {
        if let index = models.firstIndex(of: name) { return Int32(index) }
        models.append(name)
        return Int32(models.count - 1)
    }

    mutating func emailIndex(_ email: String?) -> Int32 {
        guard let email else { return 0 }
        var known = emails ?? []
        if let index = known.firstIndex(of: email) { return Int32(index + 1) }
        known.append(email)
        emails = known
        return Int32(known.count)
    }

    func email(_ index: Int32) -> String? {
        guard index > 0, let emails, emails.indices.contains(Int(index) - 1) else { return nil }
        return emails[Int(index) - 1]
    }

    /// Adds a parsed chunk. Claude writes one line per content block with the same message id,
    /// so the line with the most output wins.
    mutating func add(_ chunk: ParsedChunk, to path: String) {
        var record = files[path] ?? FileRecord(offset: 0, session: nil, raw: Data())
        var entries = record.entries
        var index: [UInt64: Int] = [:]
        for (i, entry) in entries.enumerated() { index[entry.id] = i }
        for message in chunk.messages {
            var entry = Entry(id: message.id, time: message.time,
                              input: Int32(message.tokens.input), output: Int32(message.tokens.output),
                              cacheRead: Int32(message.tokens.cacheRead), cacheWrite: Int32(message.tokens.cacheWrite),
                              model: modelIndex(message.model), email: emailIndex(message.email))
            if let i = index[message.id] {
                if entry.email == 0 { entry.email = entries[i].email }
                if entry.output >= entries[i].output { entries[i] = entry }
                else { entries[i].email = entry.email }
            } else {
                index[message.id] = entries.count
                entries.append(entry)
            }
        }
        record.entries = entries
        record.email = chunk.email ?? record.email
        record.session = record.session ?? chunk.session
        record.offset = chunk.offset
        record.tail = chunk.tail
        files[path] = record
    }
}
