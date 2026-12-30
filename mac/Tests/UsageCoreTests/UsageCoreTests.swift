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

@Test func openUsageDropsWindowsThatHaveReset() {
    let json = #"{"schema":"openusage.limits.v2","providers":{"claude@1":{"displayName":"Claude · a","stale":true,"fetchedAt":"2026-12-16T05:54:13.000Z","resources":{"session":{"used":3,"windowSeconds":18000},"weekly":{"used":67,"resetsAt":"2026-12-18T15:00:00.000Z","windowSeconds":604800}}}}}"#
    let at = { Date(timeIntervalSince1970: TimeInterval(TranscriptParser.epoch($0)!)) }
    #expect(OpenUsageLimits.parse(Data(json.utf8), now: at("2026-12-30T00:00:00.000Z")).isEmpty)
    let live = OpenUsageLimits.parse(Data(json.utf8), now: at("2026-12-17T00:00:00.000Z"))
    #expect(live.first?.weekly?.used == 67 && live.first?.session == nil && live.first?.name == "a")
}
