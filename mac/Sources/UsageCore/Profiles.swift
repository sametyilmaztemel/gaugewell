import Foundation

public struct SessionOwner: Codable, Equatable, Sendable {
    public var account: String
    public var createdAt: Double
}

public struct LimitSample: Equatable, Sendable {
    public var time: Date
    public var session: Double?
    public var weekly: Double?
    var organization: String?

    public var reading: LimitReading {
        var windows: [LimitReading.Window] = []
        if let session { windows.append(.init(id: "session", title: "5 hours", window: UsageWindow(used: session, duration: 5 * 3600))) }
        if let weekly { windows.append(.init(id: "weekly", title: "Week", window: UsageWindow(used: weekly, duration: 7 * 86_400))) }
        return LimitReading(windows: windows, readAt: time)
    }
}

/// One Claude Desktop data folder, numbered the way the `claude-manager` command numbers them.
public struct Profile: Identifiable, Equatable, Sendable {
    public var id: Int
    public var folder: String
    /// The id Claude Desktop reports. Unlike `currentAccount` it changes only with the account itself.
    public var accountID: String?
    /// An email when known, otherwise the account id.
    public var currentAccount: String?
    public var limits: LimitSample?
    public var isRunning = false
    /// The version its window runs. It stays the old one until the profile is opened again.
    public var runningVersion: String?
    public var label: String { id == 1 ? "Main" : "Account\(id)" }
}

/// Reads only session metadata, the last signed-in account id and the plan history.
/// Never opens cookies or the Keychain. `config.json` also holds Claude's sign-in cache:
/// the file is parsed in memory, but only `lastKnownAccountUuid` is kept.
final class ProfileReader {
    let support: String
    private var seen: [String: Date] = [:]
    private var settingsSeen: [String: Date] = [:]
    private var saved: [String: String] = [:]

    init(support: String) { self.support = support }

    func profiles() -> [Profile] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: support)) ?? []
        var found: [Profile] = []
        for name in names {
            let number: Int
            if name == "Claude" { number = 1 }
            else if name.hasPrefix("Claude-Account"), let n = Int(name.dropFirst("Claude-Account".count)), n > 1 { number = n }
            else { continue }
            let folder = support + "/" + name
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else { continue }
            let config = Self.object(folder + "/config.json")
            found.append(Profile(id: number, folder: folder,
                                 accountID: config?["lastKnownAccountUuid"] as? String, currentAccount: config?["lastKnownAccountUuid"] as? String,
                                 limits: Self.lastSample(folder + "/plan-usage-history.json")))
            // Organizations of an account appear as folders. A sample from any other one is not this account's.
            if let last = found.indices.last, let account = found[last].currentAccount, let organization = found[last].limits?.organization,
               !FileManager.default.fileExists(atPath: "\(folder)/claude-code-sessions/\(account)/\(organization)") { found[last].limits = nil }
        }
        return found.sorted { $0.id < $1.id }
    }

    static func object(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Email by account id from Claude Code's own settings, `~/.claude.json`, and the copies kept beside it.
    /// A new account is known this way before its first message.
    func savedEmails(home: String) -> [String: String] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).filter { $0.hasPrefix(".claude.json") }.sorted()
        for name in names {
            let path = home + "/" + name
            let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            if let modified, settingsSeen[path] == modified { continue }
            settingsSeen[path] = modified
            // A change of account must not forget the previous one, so nothing is removed here.
            guard let account = Self.object(path)?["oauthAccount"] as? [String: Any], let id = account["accountUuid"] as? String,
                  UUID(uuidString: id) != nil, let email = (account["emailAddress"] as? String).flatMap(TranscriptParser.address),
                  name == ".claude.json" || saved[id] == nil else { continue }
            saved[id] = email
        }
        return saved
    }

    static func lastSample(_ path: String) -> LimitSample? {
        guard let samples = object(path)?["samples"] as? [[String: Any]],
              let last = samples.max(by: { stamp($0) < stamp($1) }), stamp(last) > 0,
              let usage = last["u"] as? [String: Any] else { return nil }
        return LimitSample(time: Date(timeIntervalSince1970: stamp(last) / 1000),
                           session: (usage["fh"] as? NSNumber)?.doubleValue,
                           weekly: (usage["sd"] as? NSNumber)?.doubleValue, organization: last["org"] as? String)
    }

    private static func stamp(_ sample: [String: Any]) -> Double { (sample["t"] as? NSNumber)?.doubleValue ?? 0 }

    /// Session files live in `claude-code-sessions/<account>/<organization>/`. Returns whether anything changed.
    func updateOwners(_ owners: inout [String: SessionOwner], profiles: [Profile]) -> Bool {
        var changed = false
        let manager = FileManager.default
        for profile in profiles {
            let root = profile.folder + "/claude-code-sessions"
            for account in (try? manager.contentsOfDirectory(atPath: root)) ?? [] where UUID(uuidString: account) != nil {
                for organization in (try? manager.contentsOfDirectory(atPath: root + "/" + account)) ?? [] {
                    let folder = root + "/" + account + "/" + organization
                    for name in (try? manager.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".json") {
                        let path = folder + "/" + name
                        let modified = (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date
                        if let modified, seen[path] == modified { continue }
                        guard let session = Self.object(path), session["sessionId"] != nil else { continue }
                        seen[path] = modified
                        let created = (session["createdAt"] as? NSNumber)?.doubleValue ?? 0
                        for id in Self.transcriptIDs(session) {
                            let owner = SessionOwner(account: account, createdAt: created)
                            if let known = owners[id], known.createdAt <= created { continue }
                            owners[id] = owner
                            changed = true
                        }
                    }
                }
            }
        }
        return changed
    }

    static func transcriptIDs(_ session: [String: Any]) -> Set<String> {
        var ids = Set<String>()
        for key in ["cliSessionId", "lastAssistantCliSessionId"] { if let id = session[key] as? String { ids.insert(id) } }
        for key in ["priorCliSessionIds", "priorRemoteCliSessionIds"] {
            ids.formUnion((session[key] as? [Any] ?? []).compactMap { $0 as? String })
        }
        if let remote = session["sshRemoteTranscriptPath"] as? String {
            ids.insert(((remote as NSString).lastPathComponent as NSString).deletingPathExtension)
        }
        return ids
    }
}
