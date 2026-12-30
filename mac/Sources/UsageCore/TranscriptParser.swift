import Foundation

struct ParsedMessage {
    var id: UInt64
    var time: Int64
    var tokens: Tokens
    var model: String
    var email: String?
}

struct ParsedChunk {
    var messages: [ParsedMessage] = []
    var session: String?
    /// Offset just after the last complete line. An unfinished last line is read again next time.
    var offset: UInt64
    var tail: UInt64?
    /// The account signed in at the end of the chunk.
    var email: String?
}

public enum TranscriptParser {
    /// Starts at `start` when the bytes before it still match `tail`, otherwise reads the whole file again.
    static func parse(path: String, from start: UInt64, tail: UInt64? = nil, email: String? = nil) -> ParsedChunk? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let start = tail != nil && self.tail(handle, before: start) == tail ? start : 0
        guard (try? handle.seek(toOffset: start)) != nil else { return nil }
        var result = ParsedChunk(offset: start, email: start == 0 ? nil : email)
        var carry = Data()
        while true {
            let done: Bool? = autoreleasepool {
                let read: Data
                // `read` returns nil at the end of the file and throws on a real error.
                do { read = try handle.read(upToCount: 8 << 20) ?? Data() } catch { return nil }
                if read.isEmpty { return true }
                carry.append(read)
                guard let last = carry.lastIndex(of: 0x0A) else { return false }
                let complete = carry[carry.startIndex...last]
                consume(complete, into: &result)
                result.offset += UInt64(complete.count)
                carry = Data(carry[(last + 1)...])
                return false
            }
            guard let done else { return nil }
            if done {
                result.tail = self.tail(handle, before: result.offset)
                return result
            }
        }
    }

    private static func tail(_ handle: FileHandle, before offset: UInt64) -> UInt64? {
        let length = min(offset, 256)
        guard length > 0, (try? handle.seek(toOffset: offset - length)) != nil,
              let data = try? handle.read(upToCount: Int(length)), data.count == Int(length) else { return nil }
        return fnv1a(data)
    }

    private static func consume(_ data: Data, into result: inout ParsedChunk) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var cursor = 0
            while cursor < raw.count {
                let left = raw.count - cursor
                let end = memchr(base + cursor, 0x0A, left).map { base.distance(to: UnsafeRawPointer($0)) } ?? raw.count
                let line = UnsafeRawBufferPointer(start: base + cursor, count: end - cursor)
                cursor = end + 1
                if result.session == nil { result.session = sessionID(in: line) }
                if contains(line, "\"userEmail\""), let email = email(in: line) { result.email = email }
                if contains(line, "\"usage\""), contains(line, "\"assistant\""), var message = message(in: line) {
                    message.email = result.email
                    result.messages.append(message)
                }
            }
        }
    }

    private static func find(_ line: UnsafeRawBufferPointer, _ needle: StaticString) -> UnsafeRawPointer? {
        guard let base = line.baseAddress, line.count > 0 else { return nil }
        return memmem(base, line.count, needle.utf8Start, needle.utf8CodeUnitCount).map { UnsafeRawPointer($0) }
    }

    private static func contains(_ line: UnsafeRawBufferPointer, _ needle: StaticString) -> Bool {
        find(line, needle) != nil
    }

    private static func object(_ line: UnsafeRawBufferPointer) -> [String: Any]? {
        guard let base = line.baseAddress else { return nil }
        return autoreleasepool {
            let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: line.count, deallocator: .none)
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
    }

    private static func sessionID(in line: UnsafeRawBufferPointer) -> String? {
        guard contains(line, "\"sessionId\"") else { return nil }
        return object(line)?["sessionId"] as? String
    }

    /// Claude Code writes `userEmail` into each session's context, and again when the account changes.
    private static func email(in line: UnsafeRawBufferPointer) -> String? {
        guard let object = object(line), object["type"] as? String == "attachment",
              let attachment = object["attachment"] as? [String: Any], attachment["type"] as? String == "session_context",
              let text = (attachment["context"] as? [String: Any])?["userEmail"] as? String else { return nil }
        return address(in: text)
    }

    public static func address(in text: String) -> String? {
        text.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:<>()\"'")) }
            .first { word in
                let parts = word.split(separator: "@", omittingEmptySubsequences: false)
                return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".")
            }?.lowercased()
    }

    private static func message(in line: UnsafeRawBufferPointer) -> ParsedMessage? {
        guard let object = object(line), object["type"] as? String == "assistant",
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let id = (message["id"] as? String) ?? (object["uuid"] as? String),
              let stamp = object["timestamp"] as? String, let time = epoch(stamp) else { return nil }
        let model = message["model"] as? String ?? "?"
        guard model != "<synthetic>" else { return nil }
        func count(_ key: String) -> Int {
            min(max((usage[key] as? NSNumber)?.intValue ?? 0, 0), Int(Int32.max))
        }
        return ParsedMessage(
            id: fnv1a(id), time: time,
            tokens: Tokens(input: count("input_tokens"), output: count("output_tokens"),
                           cacheRead: count("cache_read_input_tokens"),
                           cacheWrite: count("cache_creation_input_tokens"), messages: 1),
            model: model)
    }

    /// Parses `2026-12-30T12:21:41.684Z`. A formatter would dominate the first scan.
    static func epoch(_ stamp: String) -> Int64? {
        let s = Array(stamp.utf8)
        guard s.count >= 20, s.last == 0x5A, s[4] == 0x2D, s[7] == 0x2D, s[10] == 0x54 else { return nil }
        func number(_ from: Int, _ length: Int) -> Int? {
            var value = 0
            for i in from..<(from + length) {
                guard s[i] >= 48, s[i] <= 57 else { return nil }
                value = value * 10 + Int(s[i] - 48)
            }
            return value
        }
        guard let y = number(0, 4), let m = number(5, 2), let d = number(8, 2),
              let hh = number(11, 2), let mm = number(14, 2), let ss = number(17, 2),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        // Days from civil (Howard Hinnant).
        let yy = m <= 2 ? y - 1 : y
        let era = yy / 400, yoe = yy - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
        return Int64(days * 86_400 + hh * 3600 + mm * 60 + ss)
    }
}
