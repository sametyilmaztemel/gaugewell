import Foundation

/// Turns account ids into emails. The email in a transcript is the account that paid for the message:
/// a session's folder shows only where the session is now.
struct Accounts {
    /// Email by session, for transcripts of the session that do not name one.
    private(set) var sessions: [String: String] = [:]
    /// Email by account id.
    private(set) var emails: [String: String] = [:]

    init(ledger: Ledger, proven: [String: String] = [:], typed: [String: String] = [:]) {
        var found: [String: [String: Int]] = [:]
        for (path, record) in ledger.files {
            var counts: [Int32: Int] = [:]
            for entry in record.entries where entry.email != 0 { counts[entry.email, default: 0] += 1 }
            for (index, count) in counts {
                if let email = ledger.email(index) { found[Self.session(path, record, ledger.owners), default: [:]][email, default: 0] += count }
            }
        }
        sessions = found.compactMapValues(Self.most)
        // One vote per session, so that a single huge session that changed hands cannot decide.
        var votes: [String: [String: Int]] = [:]
        for (session, email) in sessions {
            // An email already proven for one id cannot belong to another: that session was moved.
            if let owner = ledger.owners[session], proven[owner.account] == email || !proven.values.contains(email) { votes[owner.account, default: [:]][email, default: 0] += 1 }
        }
        emails = votes.compactMapValues(Self.most)
        emails.merge(proven) { _, known in known }
        // Typed by hand, so any real evidence wins, and an email that belongs to another id is not taken over.
        for (id, email) in typed where emails[id] == nil && !emails.values.contains(email) { emails[id] = email }
    }

    func name(_ account: String) -> String { emails[account] ?? account }

    /// A fork starts with lines copied from the old session, old id included, so a known file name comes first.
    static func session(_ path: String, _ record: FileRecord, _ owners: [String: SessionOwner]) -> String {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return owners[name] != nil ? name : record.session ?? name
    }

    private static func most(_ counts: [String: Int]) -> String? {
        counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }
}
