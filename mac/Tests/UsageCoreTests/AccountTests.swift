import Foundation
import Testing
@testable import UsageCore

/// Stands in for the vendors' tools. The browser "signs in" whatever the file `next` names.
private struct FakeTools {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cm-acc-\(UUID().uuidString)")
    var tool: String { root.path + "/tool" }

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = """
        #!/bin/bash
        dir="${CLAUDE_CONFIG_DIR:-$CODEX_HOME}"; base="\(root.path)"
        echo "$*|${ANTHROPIC_API_KEY:-none}" >> "$base/calls"
        case "$*" in
          "auth login"*|login) [ -f "$base/hang" ] && exec sleep 30; [ -f "$base/next" ] || exit 1; cp "$base/next" "$dir/who";;
          "auth logout"|logout) [ -f "$base/stuck" ] && exit 1; rm -f "$dir/who";;
          "auth status --json")
            if [ -f "$dir/who" ]; then echo "{\\"loggedIn\\":true,\\"email\\":\\"$(cat "$dir/who")\\",\\"orgName\\":\\"Org\\",\\"subscriptionType\\":\\"team\\"}"
            else echo '{"loggedIn":false}'; exit 1; fi;;
          -p*) read -r line; echo '{"type":"system"}'
            if [ -f "$base/broken" ]; then exit 1
            elif [ -f "$base/expired" ]; then echo '{"type":"control_response","response":{"subtype":"success","response":{"subscription_type":null,"rate_limits":null}}}'
            else echo '{"type":"control_response","response":{"subtype":"success","response":{"subscription_type":"team","rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":12.5,"resets_at":"2030-01-01T00:00:00.123456+00:00"},"seven_day":{"utilization":40,"resets_at":"2030-01-02T00:00:00Z"},"seven_day_opus":null}}}}'; fi; sleep 20;;
          app-server) while read -r line; do case "$line" in
              *account*read*rateLimits*|*rateLimits*) echo '{"id":2,"result":{"rateLimits":{"planType":"plus","primary":{"usedPercent":30,"windowDurationMins":300,"resetsAt":1893456000},"secondary":{"usedPercent":5,"windowDurationMins":10080}}}}';;
              *account*) echo '{"id":2,"result":{"account":{"type":"chatgpt","email":"c@example.com","planType":"plus"}}}';;
            esac; done;;
        esac
        """
        try Data(script.utf8).write(to: URL(fileURLWithPath: tool))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool)
    }
    func set(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
    func clear(_ name: String) { try? FileManager.default.removeItem(at: root.appendingPathComponent(name)) }
    func center() -> AccountCenter {
        let tool = tool
        return AccountCenter(root: root.appendingPathComponent("data"), locate: { _ in tool }, vault: KeyVault(service: "test"))
    }
    var folders: [String] { (try? FileManager.default.contentsOfDirectory(atPath: root.path + "/data/hesaplar")) ?? [] }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Test func signInReadsLimitsAndSurvivesRelaunch() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    try tools.set("next", "one@example.com")
    let account = try await tools.center().signIn(.claude, email: "one@example.com")
    #expect(account.name == "one@example.com" && account.organization == "Org" && account.error == nil)
    #expect(account.reading?.plan == "Team")
    #expect(account.reading?.windows.map(\.title) == ["5 hours", "Week"])
    #expect(account.reading?.windows.first?.window.remaining == 87.5)
    #expect(account.reading?.windows.first?.window.resetsAt == Date(timeIntervalSince1970: 1_893_456_000))
    #expect(await tools.center().list().map(\.name) == ["one@example.com"])
    #expect(try String(contentsOf: tools.root.appendingPathComponent("calls"), encoding: .utf8).contains("auth login --claudeai --email one@example.com|none"))
}

@Test func failedSignInLeavesNothingBehind() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    let center = tools.center()
    await #expect(throws: AccountError(message: "Sign-in was not completed")) { try await center.signIn(.claude) }
    #expect(await center.list().isEmpty)
    #expect(tools.folders.isEmpty)
}

@Test func signInCanBeCancelled() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    try tools.set("hang", "")
    let center = tools.center()
    let start = Date()
    Task.detached { try? await Task.sleep(for: .milliseconds(500)); center.cancelSignIn() }
    await #expect(throws: AccountError(message: "Sign-in cancelled")) { try await center.signIn(.claude) }
    #expect(Date().timeIntervalSince(start) < 10)
    #expect(tools.folders.isEmpty)
}

@Test func sameAccountTwiceKeepsOneRow() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    try tools.set("next", "one@example.com")
    let center = tools.center()
    let first = try await center.signIn(.claude)
    let second = try await center.signIn(.claude)
    #expect(await center.list().map(\.id) == [second.id])
    #expect(first.id != second.id && tools.folders == [second.id])
    try tools.set("next", "two@example.com")
    _ = try await center.signIn(.claude)
    #expect(await center.list().count == 2)
}

@Test func failureKeepsLastReadingAndBacksOff() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    try tools.set("next", "one@example.com")
    let center = tools.center()
    _ = try await center.signIn(.claude)
    try tools.set("broken", "")
    let later = Date().addingTimeInterval(400)
    let failed = try #require(await center.refresh(now: later).first)
    #expect(failed.reading?.windows.count == 2 && failed.error == "Could not read the limits" && !failed.needsLogin)
    #expect(failed.nextRead.timeIntervalSince(later) == 600)
    tools.clear("broken")
    #expect(await center.refresh(now: later.addingTimeInterval(60)).first?.error != nil)
    #expect(await center.refresh(now: later.addingTimeInterval(601)).first?.error == nil)
}

@Test func expiredSignInAsksForLoginAndIsRepaired() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    try tools.set("next", "one@example.com")
    let center = tools.center()
    let account = try await center.signIn(.claude)
    try tools.set("expired", "")
    #expect(await center.refresh(now: Date().addingTimeInterval(400)).first?.needsLogin == true)
    tools.clear("expired")
    // The browser returns someone else first: the expired row stays as it was.
    try tools.set("next", "two@example.com")
    _ = try await center.signIn(.claude, email: "one@example.com")
    #expect(await center.list().first { $0.id == account.id }?.needsLogin == true)
    try tools.set("next", "one@example.com")
    let again = try await center.signIn(.claude)
    #expect(!again.needsLogin && again.error == nil)
    #expect(await center.list().map(\.name).sorted() == ["one@example.com", "two@example.com"])
}

@Test func cancelBeforeTheSignInStartsCounts() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    try tools.set("next", "one@example.com")
    let center = tools.center()
    center.prepareSignIn()
    center.cancelSignIn()
    await #expect(throws: AccountError(message: "Sign-in cancelled")) { try await center.signIn(.claude) }
    center.prepareSignIn()
    #expect(try await center.signIn(.claude).name == "one@example.com")
}

@Test func failedSignOutKeepsTheAccount() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    try tools.set("next", "one@example.com")
    let center = tools.center()
    let account = try await center.signIn(.claude)
    try tools.set("stuck", "")
    await #expect(throws: AccountError.self) { try await center.signOut(account.id) }
    #expect(await center.list().count == 1)
    #expect(tools.folders == [account.id])
}

@Test func toolsThatIgnoreTheEndAreStopped() {
    let start = Date()
    #expect(Command.run("/bin/bash", ["-c", "trap '' TERM; while :; do sleep 0.2; done"], timeout: 1)?.status != 0)
    #expect(Date().timeIntervalSince(start) < 8)
}

@Test func expiredCodexSignInIsRecognised() {
    #expect(CodexClient.isSignedOut("Your access token could not be refreshed. Please sign in again."))
    #expect(CodexClient.isSignedOut("codex account authentication required to read rate limits"))
    #expect(!CodexClient.isSignedOut("failed to fetch codex rate limits: 503"))
}

@Test func signOutRemovesTheFolder() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    try tools.set("next", "one@example.com")
    let center = tools.center()
    let account = try await center.signIn(.claude)
    try await center.signOut(account.id)
    #expect(await center.list().isEmpty && tools.folders.isEmpty)
    #expect(try String(contentsOf: tools.root.appendingPathComponent("calls"), encoding: .utf8).contains("auth logout"))
}

@Test func codexUsesItsOwnTool() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    try tools.set("next", "ignored")
    let account = try await tools.center().signIn(.codex)
    #expect(account.name == "c@example.com" && account.reading?.plan == "Plus")
    #expect(account.reading?.windows.map(\.title) == ["5 hours", "Week"])
}

@Test func unreadableAccountListIsNotOverwritten() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    try FileManager.default.createDirectory(at: tools.root.appendingPathComponent("data"), withIntermediateDirectories: true)
    try tools.set("data/hesaplar.json", "bozuk")
    try tools.set("next", "one@example.com")
    let center = tools.center()
    await #expect(throws: AccountError.self) { try await center.signIn(.claude) }
    _ = await center.refresh()
    #expect(try String(contentsOf: tools.root.appendingPathComponent("data/hesaplar.json"), encoding: .utf8) == "bozuk")
}

@Test func balancesAreParsed() throws {
    let now = Date()
    let router = try KeyClient.parse(.openrouter, ["data": ["limit_remaining": 7.5, "usage_monthly": 2, "usage": 90]], now: now)
    #expect(router.amounts.map(\.value) == [7.5, 2])
    let deepseek = try KeyClient.parse(.deepseek, ["balance_infos": [["currency": "USD", "total_balance": "4.20"]]], now: now)
    #expect(deepseek.amounts.map(\.value) == [4.2])
    #expect(throws: AccountError.self) { try KeyClient.parse(.deepseek, [:], now: now) }
}

@Test func windowsThatHaveResetAreHidden() {
    let read = Date(timeIntervalSince1970: 1_000_000)
    let reading = LimitReading(windows: [
        .init(id: "a", title: "a", window: UsageWindow(used: 1, resetsAt: read.addingTimeInterval(60), duration: 18_000)),
        .init(id: "b", title: "b", window: UsageWindow(used: 1, resetsAt: nil, duration: 18_000)),
    ], readAt: read)
    #expect(reading.current(at: read.addingTimeInterval(120)).map(\.id) == ["b"])
    #expect(reading.current(at: read.addingTimeInterval(18_001)).isEmpty)
}

@Test func onlyVendorSignedToolsAreAccepted() throws {
    let tools = try FakeTools(); defer { tools.remove() }
    #expect(!OfficialTool.isSigned(tools.tool, team: OfficialTool.claude.team))
    #expect(!OfficialTool.isSigned("/bin/ls", team: OfficialTool.claude.team))
}

/// Uses the real tools when they are installed, with an empty folder. Signs nothing in.
@Test func realToolsReportThatNobodyIsSignedIn() throws {
    for tool in [OfficialTool.claude, .codex] {
        guard let path = tool.locate() else { continue }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cm-real-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = ToolSession(path: path, folder: folder.path, variable: tool.folderVariable)
        for read in tool == .claude ? [{ _ = try ClaudeClient.identity(session) }, { _ = try ClaudeClient.limits(session) }]
            : [{ _ = try CodexClient.identity(session) }, { _ = try CodexClient.limits(session) }] {
            #expect(throws: AccountError(message: "Sign-in needed", needsLogin: true)) { try read() }
        }
    }
}

@Test func placeholderBecomesTheRealAccount() async throws {
    let tools = try FakeTools(); defer { tools.remove() }
    let center = tools.center()
    try await center.addPlaceholders(.claude, emails: ["one@example.com", "One@example.com", "two@example.com", "bozuk"])
    #expect(await center.list().map(\.name) == ["one@example.com", "two@example.com"])
    #expect(await center.refresh(force: true).allSatisfy { $0.needsLogin })
    try tools.set("next", "one@example.com")
    _ = try await center.signIn(.claude, email: "one@example.com")
    let list = await center.list()
    #expect(list.count == 2)
    #expect(list.first { $0.name == "one@example.com" }?.reading != nil)
}

@Test func onlyANewerDownloadedClaudeCounts() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cm-upd-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    func bundle(_ path: String, _ version: String) throws {
        let folder = root.appendingPathComponent(path + "/Contents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0)
            .write(to: folder.appendingPathComponent("Info.plist"))
    }
    func pending() -> String? { PendingUpdate.version(cache: root.path + "/cache", app: root.path + "/Claude.app") }
    try bundle("Claude.app", "20.3155.2")
    #expect(pending() == nil)
    try bundle("cache/update.a/Claude.app", "20.3155.2")
    #expect(pending() == nil)
    try bundle("cache/update.b/Claude.app", "20.10192.1")
    #expect(pending() == "20.10192.1")
    try bundle("Claude.app", "20.10192.1")
    #expect(pending() == nil)
}

@Test func openCodeGoLimitsAreRead() throws {
    let now = ISO8601DateFormatter().date(from: "2027-01-01T13:14:10Z")!
    func read(_ rolling: String) throws -> LimitReading {
        let text = #"{"usage":{"rolling":\#(rolling),"weekly":{"status":"rate-limited","percent":99,"resetsAt":"2027-01-04T00:00:00.000Z"},"monthly":{"status":"ok","percent":54,"resetsAt":"2027-01-13T15:00:28.000Z"}}}"#
        return try KeyClient.parse(.opencodeGo, JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any], now: now)
    }
    // Not started: no reset time, and still shown.
    let idle = try read(#"{"status":"ok","percent":0,"resetsAt":"2027-01-01T18:14:10.316Z"}"#)
    #expect(idle.windows.map(\.title) == ["5 hours", "Week", "Month"] && idle.windows.map(\.window.remaining) == [100, 0, 46])
    #expect(idle.windows[0].window.resetsAt == nil && idle.current(at: now).count == 3 && idle.windows[2].window.duration == 31 * 86_400)
    let busy = try read(#"{"status":"ok","percent":12,"resetsAt":"2027-01-01T15:00:00.000Z"}"#)
    #expect(busy.windows[0].window.resetsAt == ISO8601DateFormatter().date(from: "2027-01-01T15:00:00Z"))
    #expect(throws: AccountError.self) { try KeyClient.parse(.opencodeGo, ["usage": [String: Any]()], now: now) }
    #expect(ProviderKind.opencodeGo.usesKey && !ProviderKind.codex.usesKey)
}
