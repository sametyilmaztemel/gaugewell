import AppKit
import Observation
import UsageCore

@MainActor @Observable
final class AppModel {
    private(set) var reading: Reading?
    private(set) var providers: [ProviderAccount] = []
    private(set) var isScanning = false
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

    func refresh() {
        guard !isScanning else { return }
        isScanning = true
        Task {
            var reading = await engine.scan()
            let profiles = reading.profiles
            let (running, providers) = await Task.detached {
                (ManagerCommand.running(profiles), OpenUsage.read())
            }.value
            for index in reading.profiles.indices { reading.profiles[index].isRunning = running.contains(reading.profiles[index].id) }
            self.reading = reading
            moveNames(reading.emails)
            self.providers = providers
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
        ids.formUnion(providers.filter { $0.kind == "claude" }.compactMap(\.email))
        ids.remove(Summary.unknown)
        let sorted = ids.sorted()
        return reading.summary.accounts[.all]?[Summary.unknown] == nil ? sorted : sorted + [Summary.unknown]
    }

    /// The email, when a custom name hides it.
    func email(_ account: String) -> String? {
        account.contains("@") && name(account) != account ? account : nil
    }

    func limits(_ account: String) -> [AccountLimits] {
        AccountLimits.find(account: account, profiles: reading?.profiles ?? [], providers: providers)
    }

    /// Claude accounts have their own rows, unless a custom name in OpenUsage hides the email.
    var otherProviders: [ProviderAccount] {
        providers.filter { $0.kind != "claude" || $0.email == nil }
    }

    /// Claude accounts whose limits are missing or old because OpenUsage is not reading them.
    var accountsWithoutLiveLimits: Int {
        let live = providers.filter { $0.kind == "claude" && !$0.isStale }
        let missing = accounts.filter { account in account != Summary.unknown && !live.contains { $0.email == account } }
        // A custom name in OpenUsage hides the email, but that account does have live limits.
        return max(missing.count - live.filter { $0.email == nil }.count, 0)
    }

    func openOpenUsage() {
        guard OpenUsage.isInstalled else {
            if let page = URL(string: "https://github.com/robinebers/openusage/releases/latest") { NSWorkspace.shared.open(page) }
            return
        }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: OpenUsage.app), configuration: .init()) { _, error in
            guard let message = error?.localizedDescription else { return }
            Task { @MainActor in self.notice = "OpenUsage açılamadı: \(message)" }
        }
        notice = "OpenUsage menü çubuğunda. Hesapları oradan ekle ya da yeniden giriş yap, limitler burada görünür."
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
