import AppKit
import Observation
import UsageCore

/// A row in the settings: a Claude account seen anywhere, or an account of another provider.
struct ManagedAccount: Identifiable {
    var id: String
    var title: String
    var detail: String
    var isSignedIn: Bool
    var canRename: Bool
    var linked: [LinkedAccount]
}

@MainActor @Observable
final class AppModel {
    private(set) var reading: Reading?
    private(set) var linked: [LinkedAccount] = []
    /// The sign-in that waits for the browser.
    private(set) var pendingLogin: ProviderKind?
    private(set) var accountProblem: String?
    /// Stays until the next sign-in: the panel is closed while the browser is in front.
    private(set) var loginNotice: String?
    private(set) var isScanning = false
    /// The Claude version that waits for every profile to close.
    private(set) var pendingUpdate: String?
    var notice: String? {
        didSet {
            noticeTimer?.cancel()
            guard notice != nil else { return }
            noticeTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                if !Task.isCancelled { self?.notice = nil }
            }
        }
    }
    var names: [String: String] = UserDefaults.standard.dictionary(forKey: "accountNames") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(names, forKey: "accountNames") }
    }

    /// Removed by the user. Their history stays in the ledger, so they can come back.
    private var hidden = Set(UserDefaults.standard.stringArray(forKey: "hiddenAccounts") ?? []) {
        didSet { UserDefaults.standard.set(hidden.sorted(), forKey: "hiddenAccounts") }
    }
    /// Email by account id, kept after a sign-out: usage that names only the id must stay with its account.
    @ObservationIgnored private var knownEmails = UserDefaults.standard.dictionary(forKey: "accountEmails") as? [String: String] ?? [:] {
        didSet { if knownEmails != oldValue { UserDefaults.standard.set(knownEmails, forKey: "accountEmails") } }
    }
    private var isRemoving = false
    var isBusy: Bool { isRemoving || pendingLogin != nil }

    @ObservationIgnored private let engine = UsageEngine()
    @ObservationIgnored private let center = AccountCenter()
    @ObservationIgnored private var isReadingLimits = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?

    func start() {
        refresh()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh(limits force: Bool = false) {
        readLimits(force: force)
        guard !isScanning else { return }
        isScanning = true
        Task {
            remember(linked)
            var reading = await engine.scan(emails: knownEmails)
            let profiles = reading.profiles
            let (running, update) = await Task.detached { (ManagerCommand.running(profiles), PendingUpdate.version()) }.value
            for index in reading.profiles.indices { reading.profiles[index].isRunning = running.contains(reading.profiles[index].id) }
            // With every profile closed the update is installing itself.
            pendingUpdate = running.isEmpty ? nil : update
            self.reading = reading
            moveNames(reading.emails)
            isScanning = false
        }
    }

    private func remember(_ accounts: [LinkedAccount]) {
        for account in accounts where account.kind == .claude {
            if let id = account.accountID { knownEmails[id] = account.name }
        }
    }

    /// A name given while only the account id was known follows the account to its email.
    private func moveNames(_ emails: [String: String]) {
        var moved = names
        for (id, email) in emails {
            guard let name = moved.removeValue(forKey: id), !name.isEmpty else { continue }
            if moved[email, default: ""].isEmpty { moved[email] = name }
        }
        if moved != names { names = moved }
        let known = Set(hidden.map { emails[$0] ?? $0 })
        if known != hidden { hidden = known }
    }

    func flush() async { await engine.flush() }

    func name(_ account: String) -> String {
        if account == Summary.unknown { return "Hesabı bilinmeyen" }
        if let name = names[account], !name.isEmpty { return name }
        return account.contains("@") ? account : "Hesap \(account.prefix(4))"
    }

    /// Usage of the accounts that are shown.
    var summary: Summary { reading?.summary.without(hidden) ?? Summary() }

    var accounts: [String] { allAccounts.filter { !hidden.contains($0) } }
    var hiddenAccounts: [String] { allAccounts.filter { hidden.contains($0) } }

    /// The position counts removed accounts too, so removing one does not recolour the others.
    func position(_ account: String) -> Int { allAccounts.firstIndex(of: account) ?? 0 }

    var manageableAccounts: [ManagedAccount] {
        let claude = accounts.map { account in
            let own = linkedClaude(account), signedIn = own.contains { !$0.needsLogin }
            let state = signedIn ? "Giriş yapıldı" : account == Summary.unknown ? "Hesabı kayıtta yazmayan oturumlar" : "Giriş yapılmadı"
            return ManagedAccount(id: account, title: name(account), detail: [email(account), state].compactMap { $0 }.joined(separator: " · "),
                                  isSignedIn: signedIn, canRename: account != Summary.unknown, linked: own)
        }
        return claude + otherAccounts.map {
            ManagedAccount(id: $0.id, title: $0.name, detail: "\($0.kind.title) · \($0.needsLogin ? "Giriş gerekiyor" : "Giriş yapıldı")",
                           isSignedIn: !$0.needsLogin, canRename: false, linked: [$0])
        }
    }

    /// Signs the accounts out here and takes them off the panel. Returns the ones that could not be removed.
    func remove(_ accounts: [ManagedAccount]) async -> Set<String> {
        guard !isBusy else { return Set(accounts.map(\.id)) }
        isRemoving = true
        defer { isRemoving = false }
        var failed: [ManagedAccount] = []
        for account in accounts {
            remember(account.linked)
            do {
                for own in account.linked { try await center.signOut(own.id) }
                if !account.linked.contains(where: { $0.kind != .claude }) { hidden.insert(account.id) }
            } catch { failed.append(account) }
        }
        linked = await center.list()
        let done = accounts.count - failed.count
        notice = failed.isEmpty ? "\(done) hesap kaldırıldı." : "Çıkış yapılamadığı için kaldırılamadı: \(failed.map(\.title).joined(separator: ", "))"
        return Set(failed.map(\.id))
    }

    func restore(_ account: String) { hidden.remove(account) }

    /// The smallest share left among the limits that were read recently.
    var lowestRemaining: Double? {
        linked.filter { $0.kind != .claude || !hidden.contains($0.name) }.compactMap(\.reading)
            .filter { Date().timeIntervalSince($0.readAt) < 3600 }
            .flatMap { $0.current() }.map(\.window.remaining).min()
    }

    /// Every account with usage or a signed-in profile, in a fixed order so that colours stay put.
    private var allAccounts: [String] {
        guard let reading else { return [] }
        var ids = Set((reading.summary.accounts[.all] ?? [:]).keys)
        ids.formUnion(reading.profiles.compactMap(\.currentAccount))
        ids.formUnion(linked.filter { $0.kind == .claude }.map(\.name))
        ids.remove(Summary.unknown)
        let sorted = ids.sorted()
        return reading.summary.accounts[.all]?[Summary.unknown] == nil ? sorted : sorted + [Summary.unknown]
    }

    /// The email, when a custom name hides it.
    func email(_ account: String) -> String? {
        account.contains("@") && name(account) != account ? account : nil
    }

    /// The same email can have a personal plan and a team seat, so there can be more than one.
    func linkedClaude(_ account: String) -> [LinkedAccount] {
        linked.filter { $0.kind == .claude && $0.name == account }
    }

    /// Claude Desktop's own rare record, for accounts whose limits were never read here.
    func desktopLimits(_ account: String) -> LimitReading? {
        guard linkedClaude(account).allSatisfy({ $0.reading == nil }) else { return nil }
        return reading?.profiles.filter { $0.currentAccount == account }.compactMap { $0.limits?.reading }.max { $0.readAt < $1.readAt }
    }

    var otherAccounts: [LinkedAccount] { linked.filter { $0.kind != .claude } }

    private func readLimits(force: Bool) {
        guard !isReadingLimits, pendingLogin == nil else { return }
        isReadingLimits = true
        Task {
            linked = await center.list()
            accountProblem = await center.problem()
            linked = await center.refresh(force: force)
            isReadingLimits = false
        }
    }

    func signIn(_ kind: ProviderKind, email: String? = nil) {
        guard pendingLogin == nil else { return }
        pendingLogin = kind
        loginNotice = nil
        center.prepareSignIn()
        Task {
            do {
                let account = try await center.signIn(kind, email: email)
                if kind == .claude {
                    hidden.remove(account.name)
                    if let id = account.accountID { hidden.remove(id) }
                }
                loginNotice = email != nil && account.name != email ? "Tarayıcıda \(account.name) açıktı, o hesap eklendi." : "\(account.name) eklendi."
            } catch { loginNotice = error.localizedDescription }
            linked = await center.list()
            pendingLogin = nil
            refresh()
        }
    }

    func cancelSignIn() { center.cancelSignIn() }

    /// Returns whether the key was accepted.
    func addKey(_ kind: ProviderKind, key: String) async -> Bool {
        do {
            let account = try await center.addKey(kind, key: key)
            notice = "\(account.name) eklendi."
            linked = await center.list()
            return true
        } catch { notice = error.localizedDescription; return false }
    }

    func signOut(_ account: LinkedAccount) {
        Task {
            do { try await center.signOut(account.id) } catch { notice = error.localizedDescription }
            linked = await center.list()
        }
    }

    func open(_ profile: Profile) {
        run("\(profile.label) açılamadı") { ManagerCommand.open(profile.id) }
    }

    func syncSSH() {
        run("SSH ayarları eşitlenemedi", success: "SSH ayarları eşitlendi. Açık profiller atlanır.") { ManagerCommand.sync() }
    }

    private func run(_ failure: String, success: String? = nil, _ action: @escaping @Sendable () -> Command.Result?) {
        notice = nil
        Task {
            let result = await Task.detached { action() }.value
            if let result, result.status == 0 { notice = success }
            else {
                let detail = result?.output.split(separator: "\n").last.map(String.init) ?? "claude-manager çalıştırılamadı"
                notice = "\(failure): \(detail)"
            }
            refresh()
        }
    }
}
