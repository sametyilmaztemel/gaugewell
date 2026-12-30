import Foundation
import Testing
@testable import UsageCore

private func line(_ id: String, session: String, output: Int, time: String = "2026-12-30T10:00:00.000Z", model: String = "claude-opus-5-6") -> String {
    #"{"type":"assistant","sessionId":"\#(session)","timestamp":"\#(time)","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":1,"output_tokens":\#(output),"cache_read_input_tokens":100,"cache_creation_input_tokens":10}}}"# + "\n"
}

private struct Home {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cm-test-\(UUID().uuidString)")
    let account = "11111111-1111-4111-8111-111111111111"
    let other = "22222222-2222-4222-8222-222222222222"
    let now = Date(timeIntervalSince1970: TimeInterval(TranscriptParser.epoch("2026-12-30T12:00:00.000Z")!))

    func write(_ path: String, _ text: String) throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    func session(_ id: String, account: String, created: Int, profile: String = "Claude") throws {
        try write("Library/Application Support/\(profile)/claude-code-sessions/\(account)/org/local_\(id).json",
                  #"{"sessionId":"local_\#(id)","cliSessionId":"\#(id)","createdAt":\#(created)}"#)
    }
    var engine: UsageEngine { UsageEngine(home: url.path) }
    func remove() { try? FileManager.default.removeItem(at: url) }
}

@Test func repeatedLinesCountOnceWithLargestOutput() async throws {
    let home = Home(); defer { home.remove() }
    try home.session("a", account: home.account, created: 1)
    try home.write(".claude/projects/p/a.jsonl", line("m1", session: "a", output: 5) + line("m1", session: "a", output: 50) + line("m2", session: "a", output: 7) + line("m3", session: "a", output: 9, model: "<synthetic>"))
    let tokens = await home.engine.scan(now: home.now).summary.accounts[.all]?[home.account]
    #expect(tokens == Tokens(input: 2, output: 57, cacheRead: 200, cacheWrite: 20, messages: 2))
}

@Test func subagentsAndRemoteFoldersBelongToTheParent() async throws {
    let home = Home(); defer { home.remove() }
    let id = "33333333-3333-4333-8333-333333333333"
    try home.session(id, account: home.account, created: 1)
    try home.write(".claude/projects/ssh-\(id)/child.jsonl", line("m1", session: "x", output: 1))
    try home.write(".claude/projects/p/\(id)/subagents/agent-1.jsonl", line("m2", session: id, output: 1))
    try home.write(".claude/projects/p/z.jsonl", line("m3", session: "z", output: 1))
    let accounts = await home.engine.scan(now: home.now).summary.accounts[.all]
    #expect(accounts?[home.account]?.messages == 2)
    #expect(accounts?[Summary.unknown]?.messages == 1)
}

@Test func forkedMessagesBelongToTheFirstSession() async throws {
    let home = Home(); defer { home.remove() }
    try home.session("old", account: home.account, created: 1)
    try home.session("new", account: home.other, created: 2, profile: "Claude-Account2")
    try home.write(".claude/projects/p/new.jsonl", line("m1", session: "new", output: 5) + line("m2", session: "new", output: 5))
    try home.write(".claude/projects/p/old.jsonl", line("m1", session: "old", output: 5))
    let accounts = await home.engine.scan(now: home.now).summary.accounts[.all]
    #expect(accounts?[home.account]?.messages == 1)
    #expect(accounts?[home.other]?.messages == 1)
}

@Test func readsOnlyCompleteLinesAndKeepsDeletedHistory() async throws {
    let home = Home(); defer { home.remove() }
    let whole = line("m1", session: "a", output: 1), next = line("m2", session: "a", output: 2)
    let engine = home.engine, path = ".claude/projects/p/a.jsonl"
    try home.write(path, whole + String(next.prefix(60)))
    #expect(await engine.scan(now: home.now).summary.total(.all).messages == 1)
    try home.write(path, whole + next)
    #expect(await engine.scan(now: home.now).summary.total(.all).output == 3)
    await engine.flush()
    try FileManager.default.removeItem(at: home.url.appendingPathComponent(path))
    #expect(await home.engine.scan(now: home.now).summary.total(.all).output == 3)
}

@Test func unreadableLedgerIsKept() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cm-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("defter.plist")
    try Data("bozuk".utf8).write(to: url)
    #expect(try Ledger.load(from: url).files.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
}

@Test func lockedLedgerIsReportedAndNotOverwritten() async throws {
    let home = Home(); defer { home.remove() }
    try home.write(".claude/projects/p/a.jsonl", line("m1", session: "a", output: 1))
    let engine = home.engine
    _ = await engine.scan(now: home.now)
    let ledger = UsageEngine.defaultLedgerURL(home: home.url.path)
    try FileManager.default.removeItem(at: home.url.appendingPathComponent(".claude/projects/p/a.jsonl"))
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: ledger.path)
    #expect(await home.engine.scan(now: home.now).error != nil)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ledger.path)
    #expect(await home.engine.scan(now: home.now).summary.total(.all).messages == 1)
}

@Test func rewrittenTranscriptIsReadAgain() async throws {
    let home = Home(); defer { home.remove() }
    let path = ".claude/projects/p/a.jsonl", engine = home.engine
    try home.write(path, line("m1", session: "a", output: 1) + line("m2", session: "a", output: 1))
    _ = await engine.scan(now: home.now)
    try home.write(path, line("m1", session: "a", output: 1) + line("n3", session: "a", output: 1) + line("n4", session: "a", output: 1))
    #expect(await engine.scan(now: home.now).summary.total(.all).messages == 4)
}

@Test func periodsUseLocalDays() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
    var ledger = Ledger()
    let message = { (id: String, time: String) in
        ParsedMessage(id: fnv1a(id), time: TranscriptParser.epoch(time)!, tokens: Tokens(output: 1), model: "m") }
    // 21:30 UTC is already the next day in Istanbul.
    ledger.add(ParsedChunk(messages: [message("a", "2026-12-29T21:30:00.000Z"), message("b", "2026-12-29T20:30:00.000Z"),
                                      message("c", "2026-12-23T22:00:00.000Z"), message("d", "2026-12-23T20:00:00.000Z")], offset: 1), to: "p/a.jsonl")
    let now = Date(timeIntervalSince1970: TimeInterval(TranscriptParser.epoch("2026-12-30T09:00:00.000Z")!))
    let summary = Summary.make(ledger: ledger, now: now, calendar: calendar)
    #expect(summary.total(.today).output == 1)
    #expect(summary.total(.week).output == 3)
    #expect(summary.total(.month).output == 4)
    #expect(summary.days.map(\.tokens.output) == [1, 1, 1, 1])
}

@Test func epochMatchesFoundation() {
    let formatter = ISO8601DateFormatter()
    for stamp in ["2024-02-29T23:59:59Z", "2026-12-30T12:21:41Z", "2027-01-01T00:00:00Z", "2000-03-01T00:00:00Z"] {
        #expect(TranscriptParser.epoch(stamp) == formatter.date(from: stamp).map { Int64($0.timeIntervalSince1970) })
    }
    #expect(TranscriptParser.epoch("bozuk") == nil)
}

@Test func findsRunningProfiles() {
    let base = "/Users/a/Library/Application Support/"
    let profiles = [Profile(id: 1, folder: base + "Claude"), Profile(id: 2, folder: base + "Claude-Account2"), Profile(id: 3, folder: base + "Claude-Account3")]
    let app = "/Applications/Claude.app/Contents/MacOS/Claude"
    #expect(ManagerCommand.running(profiles, processes: "\(app)\n\(app) --user-data-dir=\(base)Claude-Account2\n/bin/zsh") == [1, 2])
    #expect(ManagerCommand.running(profiles, processes: "\(app) --user-data-dir=\(base)Claude-Account3 --x") == [3])
}

private func context(_ email: String, session: String) -> String {
    #"{"type":"attachment","sessionId":"\#(session)","attachment":{"type":"session_context","context":{"userEmail":"The user's email address is \#(email). Use it only to identify the user."}}}"# + "\n"
}

@Test func emailInTheTranscriptBeatsTheFolder() async throws {
    let home = Home(); defer { home.remove() }
    for id in ["a", "b", "moved"] { try home.session(id, account: home.account, created: 1) }
    try home.write(".claude/projects/p/a.jsonl", line("m0", session: "a", output: 1) + context("one@example.com", session: "a") + line("m1", session: "a", output: 1))
    try home.write(".claude/projects/p/b.jsonl", context("one@example.com", session: "b") + line("m2", session: "b", output: 1))
    // Ran under another account and moved here later. One subagent has no context line.
    try home.write(".claude/projects/p/moved.jsonl", context("two@example.com", session: "moved") + (0..<9).map { line("x\($0)", session: "moved", output: 1) }.joined())
    try home.write(".claude/projects/p/moved/subagents/agent.jsonl", line("y", session: "moved", output: 1))
    // No email anywhere in this session: the folder decides.
    try home.session("silent", account: home.account, created: 1)
    try home.write(".claude/projects/p/silent.jsonl", line("z", session: "silent", output: 1))
    let accounts = await home.engine.scan(now: home.now).summary.accounts[.all]
    #expect(accounts?.mapValues(\.messages) == ["one@example.com": 4, "two@example.com": 10])
}

@Test func accountChangeInsideASessionSplitsIt() async throws {
    let home = Home(); defer { home.remove() }
    let path = ".claude/projects/p/a.jsonl", engine = home.engine
    let first = context("one@example.com", session: "a") + line("m1", session: "a", output: 1)
    try home.write(path, first)
    _ = await engine.scan(now: home.now)
    let second = first + line("m2", session: "a", output: 1)
    try home.write(path, second)
    #expect(await engine.scan(now: home.now).summary.accounts[.all]?["one@example.com"]?.messages == 2)
    try home.write(path, second + context("two@example.com", session: "a") + line("m3", session: "a", output: 1))
    #expect(await engine.scan(now: home.now).summary.accounts[.all]?["two@example.com"]?.messages == 1)
}

@Test func versionOneLedgerGainsEmailsAndKeepsDeletedHistory() async throws {
    let home = Home(); defer { home.remove() }
    try home.write(".claude/projects/p/a.jsonl", context("one@example.com", session: "a") + line("m1", session: "a", output: 1))
    var old = Ledger()
    old.version = 1
    old.emails = nil
    let message = ParsedMessage(id: fnv1a("m1"), time: 1_798_000_000, tokens: Tokens(output: 1), model: "m")
    var gone = message
    gone.id = fnv1a("gone")
    old.add(ParsedChunk(messages: [message], session: "a", offset: 999_999), to: "p/a.jsonl")
    old.add(ParsedChunk(messages: [gone], session: "g", offset: 10), to: "p/gone.jsonl")
    try old.save(to: UsageEngine.defaultLedgerURL(home: home.url.path))
    let accounts = await home.engine.scan(now: home.now).summary.accounts[.all]
    #expect(accounts?.mapValues(\.messages) == ["one@example.com": 1, Summary.unknown: 1])
}

private let openUsageJSON = #"{"schema":"openusage.limits.v2","providers":{"claude@1":{"displayName":"Claude · One@example.com","plan":"Team","stale":true,"fetchedAt":"2026-12-16T05:54:13.000Z","resources":{"session":{"unit":"percent","used":3,"limit":100,"windowSeconds":18000},"weekly":{"unit":"percent","used":67,"limit":100,"resetsAt":"2026-12-18T15:00:00.000Z","windowSeconds":604800}}},"openrouter@2":{"displayName":"OpenRouter","stale":false,"fetchedAt":"2026-12-16T05:54:13.000Z","resources":{"balance":{"kind":"balance","unit":"usd","available":4.5},"extraUsage":{"unit":"usd","used":2}}}}}"#
private func at(_ stamp: String) -> Date { Date(timeIntervalSince1970: TimeInterval(TranscriptParser.epoch(stamp)!)) }

@Test func openUsageReadsEveryProviderAndDropsWindowsThatHaveReset() throws {
    let late = OpenUsage.parse(Data(openUsageJSON.utf8), now: at("2026-12-30T00:00:00.000Z"))
    #expect(late.first { $0.kind == "claude" }?.resources.isEmpty == true)
    let live = OpenUsage.parse(Data(openUsageJSON.utf8), now: at("2026-12-17T00:00:00.000Z"))
    let claude = try #require(live.first { $0.kind == "claude" })
    #expect(claude.email == "one@example.com" && claude.window("weekly")?.remaining == 33 && claude.window("session") == nil)
    #expect(live.first { $0.kind == "openrouter" }?.resources.map(\.value) == [.amount(left: 4.5, of: nil, unit: "usd"), .spent(2, unit: "usd")])
}

@Test func currentOpenUsageReadingBeatsClaudeSample() {
    let now = at("2026-12-17T00:00:00.000Z")
    var providers = OpenUsage.parse(Data(openUsageJSON.utf8), now: now)
    let profile = Profile(id: 1, folder: "/x", currentAccount: "one@example.com", limits: LimitSample(time: at("2026-12-16T23:00:00.000Z"), session: 10, weekly: 70))
    let find = { AccountLimits.find(account: "one@example.com", profiles: [profile], providers: providers, now: now) }
    // Stale: the newer sample wins and keeps the known reset time.
    #expect(find().map(\.weekly) == [UsageWindow(used: 70, resetsAt: at("2026-12-18T15:00:00.000Z"), duration: 604_800)])
    #expect(find().first?.session?.remaining == 90)
    for i in providers.indices { providers[i].isStale = false }
    #expect(find().map(\.weekly?.used) == [67])
    // A second plan under the same email stays separate.
    var second = providers.first { $0.kind == "claude" }!
    second.id = "claude@2"
    providers.append(second)
    #expect(find().map(\.id) == ["claude@1", "claude@2"])
}

@Test func limitsFromBeforeAnAccountChangeAreDropped() {
    var ledger = Ledger()
    let start = at("2026-12-17T00:00:00.000Z")
    var profiles = [Profile(id: 1, folder: "/x", currentAccount: "A", limits: LimitSample(time: start, session: 1, weekly: 1))]
    _ = ledger.dropForeignLimits(&profiles, now: start.addingTimeInterval(60))
    #expect(profiles[0].limits != nil)
    profiles[0].currentAccount = "B"
    _ = ledger.dropForeignLimits(&profiles, now: start.addingTimeInterval(120))
    #expect(profiles[0].limits == nil)
    profiles[0].limits = LimitSample(time: start.addingTimeInterval(180), session: 1, weekly: 1)
    _ = ledger.dropForeignLimits(&profiles, now: start.addingTimeInterval(240))
    #expect(profiles[0].limits != nil)
}

@Test func forkUnderAnotherAccountKeepsOldMessagesWithTheirOwner() async throws {
    let home = Home(); defer { home.remove() }
    try home.session("old", account: home.account, created: 1)
    try home.session("fork", account: home.other, created: 2)
    let shared = line("m1", session: "old", output: 1) + line("m2", session: "old", output: 1)
    try home.write(".claude/projects/p/old.jsonl", shared)
    try home.write(".claude/projects/p/fork.jsonl", shared + context("two@example.com", session: "fork") + line("m3", session: "fork", output: 1))
    let accounts = await home.engine.scan(now: home.now).summary.accounts[.all]
    #expect(accounts?.mapValues(\.messages) == [home.account: 2, "two@example.com": 1])
}

@Test func signedInEmailIsNotGivenToAnotherAccount() async throws {
    let home = Home(); defer { home.remove() }
    try home.write(".claude.json", #"{"oauthAccount":{"accountUuid":"\#(home.account)","emailAddress":"one@example.com"}}"#)
    try home.session("moved", account: home.other, created: 1)
    try home.session("silent", account: home.other, created: 1)
    try home.write(".claude/projects/p/moved.jsonl", context("one@example.com", session: "moved") + line("m1", session: "moved", output: 1))
    try home.write(".claude/projects/p/silent.jsonl", line("m2", session: "silent", output: 1))
    let accounts = await home.engine.scan(now: home.now).summary.accounts[.all]
    #expect(accounts?.mapValues(\.messages) == ["one@example.com": 1, home.other: 1])
}
