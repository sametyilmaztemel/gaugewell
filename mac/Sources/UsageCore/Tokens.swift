import Foundation

public struct Tokens: Equatable, Sendable, Codable {
    public var input = 0, output = 0, cacheRead = 0, cacheWrite = 0, messages = 0
    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, messages: Int = 0) {
        self.input = input; self.output = output; self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite; self.messages = messages
    }
    public var total: Int { input + output + cacheRead + cacheWrite }
    /// Tokens the model processed for the first time. Cache reads repeat the same context every turn.
    public var fresh: Int { input + output + cacheWrite }
    public static func += (a: inout Tokens, b: Tokens) {
        a.input += b.input; a.output += b.output; a.cacheRead += b.cacheRead
        a.cacheWrite += b.cacheWrite; a.messages += b.messages
    }
}

/// One assistant message. Fixed 40-byte layout without padding: the ledger stores it as raw bytes.
struct Entry: Equatable {
    var id: UInt64
    var time: Int64
    var input: Int32, output: Int32, cacheRead: Int32, cacheWrite: Int32
    var model: Int32
    /// Index into `Ledger.emails` plus one, or zero when the transcript did not say.
    var email: Int32 = 0

    var tokens: Tokens {
        Tokens(input: Int(input), output: Int(output), cacheRead: Int(cacheRead),
               cacheWrite: Int(cacheWrite), messages: 1)
    }
}

/// Stable across launches, unlike `Hasher`.
func fnv1a(_ text: String) -> UInt64 { fnv1a(text.utf8) }

func fnv1a(_ bytes: some Sequence<UInt8>) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
    return hash
}
