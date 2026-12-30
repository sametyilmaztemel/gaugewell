import AppKit
import Observation
import UsageCore

@MainActor @Observable
final class AppModel {
    private(set) var reading: Reading?
    private(set) var limits: [LiveLimit] = []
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
            let (running, limits) = await Task.detached {
                (ManagerCommand.running(profiles), OpenUsageLimits.read())
            }.value
            for index in reading.profiles.indices { reading.profiles[index].isRunning = running.contains(reading.profiles[index].id) }
            self.reading = reading
            self.limits = limits
            isScanning = false
        }
    }

    func flush() async { await engine.flush() }

    func name(_ account: String) -> String {
        if account == Summary.unknown { return "Hesabı bilinmeyen" }
        if let name = names[account], !name.isEmpty { return name }
        return "Hesap \(account.prefix(4))"
    }

    /// Every account with usage or a signed-in profile, in a fixed order so that colours stay put.
    var accounts: [String] {
        guard let reading else { return [] }
        var ids = Set((reading.summary.accounts[.all] ?? [:]).keys)
        ids.formUnion(reading.profiles.compactMap(\.currentAccount))
        ids.remove(Summary.unknown)
        let sorted = ids.sorted()
        return reading.summary.accounts[.all]?[Summary.unknown] == nil ? sorted : sorted + [Summary.unknown]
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
