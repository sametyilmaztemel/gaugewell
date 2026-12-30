import Foundation

/// Turns account ids into emails. The email in a transcript is the account that paid for the message:
/// a session's folder shows only where the session is now.
struct Accounts {
    /// Email by session, for transcripts of the session that do not name one.
    private(set) var sessions: [String: String] = [:]
    /// Email by account id.
    private(set) var emails: [String: String] = [:]

    init(ledger: Ledger, signedIn: (id: String, email: String)? = nil) {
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
            // The email of the signed-in account cannot belong to another id: that session was moved.
            if let owner = ledger.owners[session], signedIn == nil || email != signedIn?.email || owner.account == signedIn?.id { votes[owner.account, default: [:]][email, default: 0] += 1 }
        }
        emails = votes.compactMapValues(Self.most)
        if let signedIn { emails[signedIn.id] = signedIn.email }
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
