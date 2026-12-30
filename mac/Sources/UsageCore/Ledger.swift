import Foundation

/// What was read from each transcript. Kept after Claude deletes a transcript, so history survives.
struct FileRecord: Codable {
    var offset: UInt64
    var session: String?
    var raw: Data
    /// Hash of the bytes just before `offset`. A mismatch means the transcript was rewritten.
    var tail: UInt64?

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
    static let currentVersion = 1
    var version = Ledger.currentVersion
    var models: [String] = []
    var files: [String: FileRecord] = [:]
    var owners: [String: SessionOwner] = [:]

    /// Throws rather than starting empty when history exists but cannot be read, so it is never overwritten.
    static func load(from url: URL) throws -> Ledger {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Ledger() }
        guard let ledger = try? PropertyListDecoder().decode(Ledger.self, from: data),
              ledger.version == currentVersion else {
            let kept = url.deletingPathExtension().appendingPathExtension("okunamadi-\(Int(Date().timeIntervalSince1970)).plist")
            try FileManager.default.moveItem(at: url, to: kept)
            return Ledger()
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

    /// Adds a parsed chunk. Claude writes one line per content block with the same message id,
    /// so the line with the most output wins.
    mutating func add(_ chunk: ParsedChunk, to path: String) {
        var record = files[path] ?? FileRecord(offset: 0, session: nil, raw: Data())
        var entries = record.entries
        var index: [UInt64: Int] = [:]
        for (i, entry) in entries.enumerated() { index[entry.id] = i }
        for message in chunk.messages {
            let entry = Entry(id: message.id, time: message.time,
                              input: Int32(message.tokens.input), output: Int32(message.tokens.output),
                              cacheRead: Int32(message.tokens.cacheRead), cacheWrite: Int32(message.tokens.cacheWrite),
                              model: modelIndex(message.model))
            if let i = index[message.id] {
                if entry.output >= entries[i].output { entries[i] = entry }
            } else {
                index[message.id] = entries.count
                entries.append(entry)
            }
        }
        record.entries = entries
        record.session = record.session ?? chunk.session
        record.offset = chunk.offset
        record.tail = chunk.tail
        files[path] = record
    }
}
