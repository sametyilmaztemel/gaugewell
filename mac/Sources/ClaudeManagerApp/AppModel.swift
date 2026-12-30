import AppKit
import Observation
import UsageCore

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
            let known = linked.filter { $0.kind == .claude }
            let emails = Dictionary(known.compactMap { account in account.accountID.map { ($0, account.name) } }) { first, _ in first }
            var reading = await engine.scan(emails: emails)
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

    /// A name given while only the account id was known follows the account to its email.
    private func moveNames(_ emails: [String: String]) {
        var moved = names
        for (id, email) in emails {
            guard let name = moved.removeValue(forKey: id), !name.isEmpty else { continue }
            if moved[email, default: ""].isEmpty { moved[email] = name }
        }
        if moved != names { names = moved }
    }

    func flush() async { await engine.flush() }

    func name(_ account: String) -> String {
        if account == Summary.unknown { return "Hesabı bilinmeyen" }
        if let name = names[account], !name.isEmpty { return name }
        return account.contains("@") ? account : "Hesap \(account.prefix(4))"
    }

    /// Every account with usage or a signed-in profile, in a fixed order so that colours stay put.
    var accounts: [String] {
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
