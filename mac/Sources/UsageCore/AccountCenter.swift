import Foundation

/// Signs accounts in and out and reads their limits. One tool runs at a time.
public actor AccountCenter {
    private let queue = DispatchSerialQueue(label: "com.x13.claude-manager.accounts", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public static let interval: TimeInterval = 300
    private let root: URL
    private let locate: @Sendable (OfficialTool) -> String?
    private let vault: KeyVault
    private var tools: [OfficialTool: String] = [:]
    private var accounts: [LinkedAccount] = []
    private var loadError: String?
    private let login = LoginProcess()

    public init(root: URL? = nil) {
        self.init(root: root ?? UsageEngine.defaultLedgerURL().deletingLastPathComponent(), locate: { $0.locate() }, vault: KeyVault())
    }

    init(root: URL, locate: @escaping @Sendable (OfficialTool) -> String?, vault: KeyVault) {
        self.root = root
        self.locate = locate
        self.vault = vault
        let file = root.appendingPathComponent("hesaplar.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            accounts = try JSONDecoder().decode([LinkedAccount].self, from: Data(contentsOf: file))
        } catch { loadError = "The account list could not be read and was left as it is: \(error.localizedDescription)" }
    }

    public func list() -> [LinkedAccount] { accounts }
    public func problem() -> String? { loadError }

    // MARK: Signing in

    /// Opens the vendor's sign-in page in the browser and waits for it. Always uses a fresh folder: the browser may
    /// return another account than expected, and that must not overwrite an existing sign-in.
    public func signIn(_ kind: ProviderKind, email: String? = nil) throws -> LinkedAccount {
        try writable()
        let tool = kind == .codex ? OfficialTool.codex : .claude
        let account = UUID().uuidString.lowercased()
        let session = try session(tool, account)
        do {
            let arguments = tool == .codex ? ["login"] : ["auth", "login", "--claudeai"] + (email.map { ["--email", $0] } ?? [])
            guard login.begin() else { throw AccountError(message: "Sign-in cancelled") }
            defer { login.end() }
            let result = session.run(arguments, timeout: 600) { self.login.attach($0) }
            if login.isCancelled { throw AccountError(message: "Sign-in cancelled") }
            guard result?.status == 0 else { throw AccountError(message: "Sign-in was not completed") }
            let identity = try tool == .codex ? CodexClient.identity(session) : ClaudeClient.identity(session)
            // The same account again: the new sign-in takes over, so an expired one is repaired.
            if let known = accounts.first(where: { $0.kind == kind && Self.isSame($0, identity) }) {
                logOut(known)
                forget(known)
            }
            var linked = LinkedAccount(id: account, kind: kind, name: identity.name, organization: identity.organization, accountID: identity.accountID)
            refresh(&linked, session: session, now: Date())
            store(linked)
            try save()
            return linked
        } catch {
            let failed = LinkedAccount(id: account, kind: kind, name: "")
            logOut(failed)
            forget(failed)
            throw error
        }
    }

    /// Call when the user asks for a sign-in, before `signIn` waits its turn, so that a cancel in between counts.
    public nonisolated func prepareSignIn() { login.reset() }
    public nonisolated func cancelSignIn() { login.cancel() }

    /// One email can have several plans, and a Codex account may not report an email at all.
    private static func isSame(_ account: LinkedAccount, _ identity: Identity) -> Bool {
        guard account.name == identity.name else { return false }
        if account.isPlaceholder { return true }
        guard account.organization == identity.organization else { return false }
        return account.kind != .codex || (identity.name.contains("@") && account.reading?.plan == identity.plan)
    }

    public func addKey(_ kind: ProviderKind, key: String) async throws -> LinkedAccount {
        try writable()
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AccountError(message: "The API key is empty") }
        let now = Date()
        let reading = try await KeyClient.limits(kind, key: key, now: now)
        let known = accounts.filter { $0.kind == kind }
        // The same key keeps its row. A rejected key is replaced instead of leaving a dead row behind.
        let id = known.first { (try? vault.key(for: $0.id)) == key }?.id ?? known.first(where: \.needsLogin)?.id ?? UUID().uuidString.lowercased()
        try vault.save(key, for: id)
        let names = Set(known.map(\.name))
        let free = ([kind.title] + (2...(known.count + 2)).map { "\(kind.title) \($0)" }).first { !names.contains($0) }
        let name = known.first { $0.id == id }?.name ?? free ?? kind.title
        let linked = LinkedAccount(id: id, kind: kind, name: name, reading: reading, nextRead: now.addingTimeInterval(Self.interval))
        store(linked)
        try save()
        return linked
    }

    /// Lists accounts known by email only. They turn into real ones on their first sign-in.
    public func addPlaceholders(_ kind: ProviderKind, emails: [String]) throws {
        try writable()
        for email in emails.compactMap(TranscriptParser.address) where !accounts.contains(where: { $0.kind == kind && $0.name == email }) {
            accounts.append(LinkedAccount(id: UUID().uuidString.lowercased(), kind: kind, name: email, error: "Sign-in needed", needsLogin: true))
        }
        try save()
    }

    public func signOut(_ id: String) throws {
        try writable()
        guard let account = accounts.first(where: { $0.id == id }) else { return }
        // An expired sign-in has nothing left to end, so it can always be removed.
        guard logOut(account) || account.needsLogin else { throw AccountError(message: "Signing out did not finish. Try again") }
        forget(account)
        try save()
    }

    // MARK: Reading

    /// Reads the accounts that are due. A failure keeps the last reading and waits longer each time.
    public func refresh(force: Bool = false, now: Date = Date()) async -> [LinkedAccount] {
        for id in accounts.map(\.id) {
            guard var account = accounts.first(where: { $0.id == id }), !account.needsLogin,
                  force ? now.timeIntervalSince(account.reading?.readAt ?? .distantPast) > 60 : account.nextRead <= now else { continue }
            if account.kind.usesKey {
                do { succeed(&account, try await KeyClient.limits(account.kind, key: vault.key(for: id), now: now), now: now) }
                catch { fail(&account, error, now: now) }
            } else {
                do { refresh(&account, session: try session(account.kind == .codex ? .codex : .claude, id), now: now) }
                catch { fail(&account, error, now: now) }
            }
            // It may have been signed out while a request was under way.
            if accounts.contains(where: { $0.id == id }) { store(account) }
        }
        if loadError == nil, !accounts.isEmpty { try? save() }
        return accounts
    }

    private func refresh(_ account: inout LinkedAccount, session: ToolSession, now: Date) {
        do { succeed(&account, try account.kind == .codex ? CodexClient.limits(session, now: now) : ClaudeClient.limits(session, now: now), now: now) }
        catch { fail(&account, error, now: now) }
    }

    private func succeed(_ account: inout LinkedAccount, _ reading: LimitReading, now: Date) {
        account.reading = reading
        account.error = nil
        account.needsLogin = false
        account.failures = 0
        account.nextRead = now.addingTimeInterval(Self.interval)
    }

    private func fail(_ account: inout LinkedAccount, _ error: Error, now: Date) {
        account.error = error.localizedDescription
        account.needsLogin = (error as? AccountError)?.needsLogin ?? false
        account.failures += 1
        account.nextRead = now.addingTimeInterval(min(Self.interval * pow(2, Double(min(account.failures, 4))), 3600))
    }

    // MARK: Files

    private func folder(_ id: String) -> URL { root.appendingPathComponent("hesaplar").appendingPathComponent(id) }

    private func session(_ tool: OfficialTool, _ id: String) throws -> ToolSession {
        if tools[tool].map({ !FileManager.default.isExecutableFile(atPath: $0) }) ?? true { tools[tool] = locate(tool) }
        guard let path = tools[tool] else {
            throw AccountError(message: tool == .codex ? "The Codex tool is missing. Install the ChatGPT app." : "The Claude Code tool is missing. Open the Code tab in the Claude app once.")
        }
        let folder = folder(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return ToolSession(path: path, folder: folder.path, variable: tool.folderVariable)
    }

    /// Signs out through the tool, so that it removes its own credential.
    @discardableResult
    private func logOut(_ account: LinkedAccount) -> Bool {
        if account.kind.usesKey { return true }
        let tool = account.kind == .codex ? OfficialTool.codex : .claude
        guard FileManager.default.fileExists(atPath: folder(account.id).path) else { return true }
        return (try? session(tool, account.id))?.run(tool == .codex ? ["logout"] : ["auth", "logout"], timeout: 30)?.status == 0
    }

    private func forget(_ account: LinkedAccount) {
        if account.kind.usesKey { vault.remove(account.id) } else { try? FileManager.default.removeItem(at: folder(account.id)) }
        accounts.removeAll { $0.id == account.id }
    }

    private func store(_ account: LinkedAccount) {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) { accounts[index] = account } else { accounts.append(account) }
    }

    private func writable() throws { if let loadError { throw AccountError(message: loadError) } }

    private func save() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("hesaplar.json")
        try JSONEncoder().encode(accounts).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// Lets the panel cancel a sign-in while the actor waits for the browser.
private final class LoginProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func reset() { lock.withLock { cancelled = false } }
    func begin() -> Bool { lock.withLock { process = nil; return !cancelled } }
    func attach(_ started: Process) { lock.withLock { process = started; if cancelled { started.stop() } } }
    func end() { lock.withLock { process = nil } }
    func cancel() { lock.withLock { cancelled = true; process?.stop() } }
}
