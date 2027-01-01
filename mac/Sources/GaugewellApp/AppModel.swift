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
    private(set) var installedVersion: String?
    /// What the app is doing to the Claude windows right now.
    private(set) var desktopStage: String?
    private(set) var isCheckingVersion = false
    private(set) var versionNotice: String?
    private(set) var server: ServerStatus?
    private(set) var serverProblem: String?
    /// What the servers used so far, per day.
    private var archive = ServerArchive()
    /// False when the file could not be read, so that it is not overwritten.
    @ObservationIgnored private var canSaveArchive = false
    private(set) var archiveProblem: String?
    /// The API credit per host, as the user entered it.
    private var credits: [String: APICredit] = [:]
    private(set) var isSavingCredit = false
    /// The SSH host of the team accounts. Empty turns the section off.
    private(set) var serverHost = UserDefaults.standard.string(forKey: "serverHost") ?? ""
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
    /// Emails entered by hand for accounts that nothing names yet.
    private var typedEmails = UserDefaults.standard.dictionary(forKey: "typedEmails") as? [String: String] ?? [:] {
        didSet { if typedEmails != oldValue { UserDefaults.standard.set(typedEmails, forKey: "typedEmails") } }
    }
    @ObservationIgnored private var needsRescan = false
    private var isRemoving = false
    var isBusy: Bool { isRemoving || pendingLogin != nil }

    @ObservationIgnored private let engine = UsageEngine()
    @ObservationIgnored private let center = AccountCenter()
    @ObservationIgnored private var isReadingLimits = false
    @ObservationIgnored private var isReadingServer = false
    @ObservationIgnored private var nextServerRead = Date.distantPast
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?

    func start() {
        loadArchive()
        refresh()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// `rescan` repeats a scan that is already under way, because it started with older account names.
    func refresh(limits force: Bool = false, rescan: Bool = false) {
        readLimits(force: force)
        readServer(force: force)
        guard !isScanning else { needsRescan = needsRescan || rescan; return }
        isScanning = true
        Task {
            remember(linked)
            var reading = await engine.scan(emails: knownEmails, typed: typedEmails)
            let profiles = reading.profiles
            let (running, update, installed) = await Task.detached {
                (ManagerCommand.instances(profiles), PendingUpdate.version(), PendingUpdate.installed())
            }.value
            for index in reading.profiles.indices {
                let pids = running[reading.profiles[index].id]
                reading.profiles[index].isRunning = pids != nil
                reading.profiles[index].runningVersion = pids.flatMap { ManagerCommand.runningVersion(reading.profiles[index], pids: $0) }
            }
            installedVersion = installed
            // With every profile closed the update is installing itself.
            pendingUpdate = running.isEmpty ? nil : update
            self.reading = reading
            if reading.isComplete {
                // Kept across launches: the settings file names only the account signed in last.
                knownEmails.merge(reading.savedEmails) { _, fresh in fresh }
                moveNames(reading.emails)
                showNewSignIns(reading.profiles)
            }
            isScanning = false
            if needsRescan { needsRescan = false; refresh() }
        }
    }

    /// Keeps the last answer when the server cannot be reached. Its rows show how old they are.
    private func readServer(force: Bool) {
        guard !serverHost.isEmpty, !isReadingServer, force || nextServerRead <= Date() else { return }
        isReadingServer = true
        let host = serverHost
        Task {
            let answer = await Task.detached { Swift.Result { try ServerStatus.read(host: host) } }.value
            isReadingServer = false
            // The host may have been changed while this one was answering.
            guard host == serverHost else { readServer(force: true); return }
            switch answer {
            case .success(let status): server = status; serverProblem = nil; keep(status, of: host)
            case .failure(let error): serverProblem = error.localizedDescription
            }
            nextServerRead = Date().addingTimeInterval(AccountCenter.interval)
        }
    }

    private func loadArchive() {
        if let data = UserDefaults.standard.data(forKey: "apiCredits"), let saved = try? JSONDecoder().decode([String: APICredit].self, from: data) { credits = saved }
        do { archive = try ServerArchive.load(); canSaveArchive = true }
        catch { archiveProblem = "The server history could not be read and was left as it is: \(error.localizedDescription)" }
    }

    private func keep(_ status: ServerStatus, of host: String) {
        let before = archive.hosts[host] ?? ServerHistory()
        var after = before
        after.merge(status)
        guard after != before else { return }
        archive.hosts[host] = after
        guard canSaveArchive else { return }
        do { try archive.save(); archiveProblem = nil }
        catch { archiveProblem = "The server history could not be saved: \(error.localizedDescription)" }
    }

    /// Workers and API of the server that is set. Empty without one.
    var serverHistory: ServerHistory { serverHost.isEmpty ? ServerHistory() : archive.hosts[serverHost] ?? ServerHistory() }

    /// Everything that is shown: this Mac, the workers and the API.
    func total(_ period: Period) -> Tokens {
        var sum = summary.total(period)
        sum += serverHistory.workers(period)
        sum += serverHistory.api(period)
        return sum
    }

    var credit: APICredit? { credits[serverHost] }

    /// Reads the server first, so that what was spent before this moment is not taken off. Returns whether the amount was accepted.
    func setCredit(_ text: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), host = serverHost
        guard let amount = APICredit.amount(in: text) else { notice = "This is not an amount in dollars: \(text)"; return false }
        guard !isSavingCredit else { return false }
        isSavingCredit = true
        defer { isSavingCredit = false }
        do {
            let status = try await Task.detached { try ServerStatus.read(host: host) }.value
            keep(status, of: host)
            if host == serverHost { server = status; serverProblem = nil }
        } catch { notice = "The balance was not saved, because the server could not be read: \(error.localizedDescription)"; return false }
        guard let status = host == serverHost ? server : nil, let credit = APICredit(amount: amount, status: status, history: archive.hosts[host] ?? ServerHistory()) else {
            notice = "The balance was not saved, because the server could not say what the API has spent until now. Try again in a minute."
            return false
        }
        credits[host] = credit
        saveCredits()
        return true
    }

    func removeCredit() { credits[serverHost] = nil; saveCredits() }

    private func saveCredits() {
        if let data = try? JSONEncoder().encode(credits) { UserDefaults.standard.set(data, forKey: "apiCredits") }
    }

    var isReadingServerNow: Bool { !serverHost.isEmpty && server == nil && serverProblem == nil }

    /// Returns whether the host was accepted.
    func setServer(_ text: String) -> Bool {
        let host = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard host.isEmpty || ServerStatus.isValidHost(host) else { notice = "This is not an SSH host name: \(host)"; return false }
        guard host != serverHost else { return true }
        serverHost = host
        UserDefaults.standard.set(host, forKey: "serverHost")
        server = nil
        serverProblem = nil
        readServer(force: true)
        return true
    }

    private func remember(_ accounts: [LinkedAccount]) {
        for account in accounts where account.kind == .claude {
            if let id = account.accountID { knownEmails[id] = account.name }
        }
    }

    /// A name given while only the account id was known follows the account to its email.
    private func moveNames(_ emails: [String: String]) {
        var emails = emails, moved = names
        // The real email has turned up: what was attached to the typed one follows it.
        for (id, typed) in typedEmails {
            guard let real = emails[id], real != typed else { continue }
            typedEmails[id] = nil
            if !emails.values.contains(typed) { emails[typed] = real }
        }
        for (id, email) in emails {
            guard let name = moved.removeValue(forKey: id), !name.isEmpty else { continue }
            if moved[email, default: ""].isEmpty { moved[email] = name }
        }
        if moved != names { names = moved }
        let known = Set(hidden.map { emails[$0] ?? $0 })
        if known != hidden { hidden = known }
    }

    /// Signing a profile in to an account that was removed from the panel brings it back.
    /// Compares ids: an account that merely gets its email has not been signed in again.
    private func showNewSignIns(_ profiles: [Profile]) {
        let previous = UserDefaults.standard.dictionary(forKey: "profileAccountIDs") as? [String: String]
        var current = previous ?? [:]
        for profile in profiles {
            guard let id = profile.accountID else { continue }
            if let previous, previous["\(profile.id)"] != id {
                hidden.remove(id)
                if let account = profile.currentAccount { hidden.remove(account) }
            }
            current["\(profile.id)"] = id
        }
        if current != previous { UserDefaults.standard.set(current, forKey: "profileAccountIDs") }
    }

    /// The id of an account that has no email, or only one entered by hand, which can still be corrected.
    private func unconfirmedID(_ account: String) -> String? {
        UUID(uuidString: account) != nil ? account : typedEmails.first { $0.value == account && knownEmails[$0.key] == nil }?.key
    }

    /// Known only by its id: no message yet, and no saved settings name it.
    func isUnnamed(_ account: String) -> Bool { UUID(uuidString: account) != nil }
    func canSetEmail(_ account: String) -> Bool { unconfirmedID(account) != nil }

    /// An email entered for an unconfirmed account links it, anything else is a name.
    func rename(_ account: String, to text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = unconfirmedID(account), text.contains("@") else { names[account] = text; return }
        guard let email = TranscriptParser.address(in: text) else { notice = "This is not an email address: \(text)"; return }
        // Two ids under one email would add their usage together.
        guard !(reading?.emails ?? [:]).merging(knownEmails, uniquingKeysWith: { _, known in known }).contains(where: { $0.key != id && $0.value == email }) else {
            notice = "\(email) is already another account."
            return
        }
        typedEmails[id] = email
        if account != id, let name = names.removeValue(forKey: account) { names[email] = name }
        refresh(rescan: true)
    }

    func flush() async { await engine.flush() }

    func name(_ account: String) -> String {
        if account == Summary.unknown { return "Unknown account" }
        if let name = names[account], !name.isEmpty { return name }
        return account.contains("@") ? account : "New account (\(account.prefix(4)))"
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
            let state = signedIn ? "Signed in" : account == Summary.unknown ? "Sessions that name no account" : "Not signed in"
            return ManagedAccount(id: account, title: name(account), detail: [email(account), state].compactMap { $0 }.joined(separator: " · "),
                                  isSignedIn: signedIn, canRename: account != Summary.unknown, linked: own)
        }
        return claude + otherAccounts.map {
            ManagedAccount(id: $0.id, title: $0.name, detail: "\($0.kind.title) · \($0.needsLogin ? "Sign-in needed" : "Signed in")",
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
        notice = failed.isEmpty ? "Removed \(done) \(done == 1 ? "account" : "accounts")." : "Not removed, because signing out failed: \(failed.map(\.title).joined(separator: ", "))"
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
                loginNotice = email != nil && account.name != email ? "The browser was signed in as \(account.name), so that account was added." : "Added \(account.name)."
            } catch { loginNotice = error.localizedDescription }
            linked = await center.list()
            pendingLogin = nil
            refresh(rescan: true)
        }
    }

    func cancelSignIn() { center.cancelSignIn() }

    /// Returns whether the key was accepted.
    func addKey(_ kind: ProviderKind, key: String) async -> Bool {
        do {
            let account = try await center.addKey(kind, key: key)
            notice = "Added \(account.name)."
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

    /// Whether a new version is installed and this window still runs the old one.
    func needsRestart(_ profile: Profile) -> Bool {
        guard let running = profile.runningVersion, let installedVersion else { return false }
        return running.compare(installedVersion, options: .numeric) == .orderedAscending
    }

    func close(_ profile: Profile) {
        control("Closing \(profile.label)…") { desktop, _ in
            let open = await desktop.close([profile.id])
            return open.isEmpty ? nil : "\(profile.label) has not closed yet. Its window may be asking you something."
        }
    }

    /// Restarts one profile when that is enough. A downloaded update needs every profile closed.
    func update(_ profile: Profile) {
        guard let pendingUpdate, !needsRestart(profile) else {
            control("Reopening \(profile.label)…") { [weak self] desktop, report in
                await self?.message(desktop.restart(profile.id, report: report), success: "Restarted \(profile.label).")
            }
            return
        }
        let agreed = Set((reading?.profiles ?? []).filter(\.isRunning).map(\.id))
        control("Closing the Claude windows…") { [weak self] desktop, report in
            await self?.message(desktop.update(to: pendingUpdate, agreed: agreed, report: report), success: "Installed Claude \(pendingUpdate).")
        }
    }

    private func control(_ start: String, _ action: @escaping @Sendable (DesktopControl, @escaping @Sendable (DesktopControl.Stage) async -> Void) async -> String?) {
        guard desktopStage == nil, let reading else { return }
        desktopStage = start
        versionNotice = nil
        let desktop = DesktopControl(profiles: reading.profiles)
        Task {
            let result = await Task.detached {
                await action(desktop) { stage in await self.show(stage) }
            }.value
            versionNotice = result
            desktopStage = nil
            refresh()
        }
    }

    private func show(_ stage: DesktopControl.Stage) {
        desktopStage = switch stage {
        case .closing: "Closing Claude…"
        case .installing: "Installing the update…"
        case .reopening: "Reopening the profiles…"
        }
    }

    private func message(_ result: DesktopControl.Result, success: String) -> String {
        func names(_ ids: [Int]) -> String { ids.map { id in id == 1 ? "Main" : "Account\(id)" }.joined(separator: ", ") }
        let text = switch result.outcome {
        case .done: success
        case .stillOpen(let ids): "Not updated, because this has not closed yet: \(names(ids)). If it closes after you answer its question, open it again here."
        case .notInstalled: "The update was not installed. Try again once Claude has downloaded it again."
        case .changed: "Another profile was opened in the meantime, so nothing was closed. Check the list and try again."
        }
        return result.unopened.isEmpty ? text : "\(text) These closed but did not reopen, so open them yourself: \(names(result.unopened))."
    }

    func dismissVersionNotice() { versionNotice = nil }

    func checkVersion() {
        guard !isCheckingVersion else { return }
        isCheckingVersion = true
        versionNotice = nil
        Task {
            do {
                let latest = try await LatestRelease.version()
                if let installedVersion, latest.compare(installedVersion, options: .numeric) != .orderedDescending { versionNotice = "Claude is up to date: \(installedVersion)." }
                else if let pendingUpdate {
                    versionNotice = latest.compare(pendingUpdate, options: .numeric) == .orderedDescending
                        ? "Claude \(latest) is out. \(pendingUpdate) is downloaded and waiting to be installed."
                        : "Claude \(pendingUpdate) is downloaded and waiting to be installed."
                }
                else { versionNotice = "Claude \(latest) is out. An open profile downloads it in the background, and Update appears here once it is ready." }
            } catch { versionNotice = error.localizedDescription }
            isCheckingVersion = false
        }
    }

    func open(_ profile: Profile) {
        versionNotice = nil
        run("Could not open \(profile.label)") { ManagerCommand.open(profile.id) }
    }

    func syncSSH() {
        run("Could not sync the SSH settings", success: "Synced the SSH settings. Open profiles are skipped.") { ManagerCommand.sync() }
    }

    private func run(_ failure: String, success: String? = nil, _ action: @escaping @Sendable () -> Command.Result?) {
        notice = nil
        Task {
            let result = await Task.detached { action() }.value
            if let result, result.status == 0 { notice = success }
            else {
                let detail = result?.output.split(separator: "\n").last.map(String.init) ?? "the gaugewell command could not run"
                notice = "\(failure): \(detail)"
            }
            refresh()
        }
    }
}
