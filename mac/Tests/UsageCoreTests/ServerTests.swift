import Foundation
import Testing
@testable import UsageCore

private let answer = #"{"version":1,"generatedAt":1798653792,"workers":1,"workerLimit":2,"paused":false,"accounts":[{"slot":1,"isLead":false,"email":"w@example.com","needsLogin":false,"limitsRead":true,"windows":[{"id":"five_hour","title":"5 hours","used":2,"resetsAt":"2026-12-30T22:30:00.123456+00:00","seconds":18000},{"id":"seven_day","title":"Week","used":40,"resetsAt":null,"seconds":604800}],"loginEnds":1798913000,"running":1,"usage":{"today":{"total":[1,2,3,4,5],"roles":{"review":[0,1,0,0,1],"implement":[1,1,3,4,4]},"models":{"claude-sonnet-5-6":[1,2,3,4,5]}}}},{"slot":4,"isLead":true,"email":"","needsLogin":true,"limitsRead":false,"windows":[],"loginEnds":null,"running":0,"usage":{}}]}"#

@Test func serverAnswerIsRead() throws {
    let status = try ServerStatus.parse(answer)
    let worker = status.accounts[0], lead = status.accounts[1]
    #expect(worker.tokens(.today) == Tokens(input: 1, output: 2, cacheRead: 3, cacheWrite: 4, messages: 5))
    #expect(worker.roles(.today).map(\.name) == ["implement", "review"])
    #expect(worker.tokens(.week) == Tokens() && worker.tokens(.all) == Tokens())
    let limits = worker.limits(readAt: status.readAt)
    #expect(limits.windows.map(\.window.remaining) == [98, 60])
    #expect(limits.windows[0].window.resetsAt == Date(timeIntervalSince1970: TimeInterval(TranscriptParser.epoch("2026-12-30T22:30:00Z")!)))
    #expect(worker.daysOfLogin(now: status.readAt) == 3 && worker.daysOfLogin(now: status.readAt.addingTimeInterval(-10 * 86_400)) == nil)
    #expect(lead.needsLogin && lead.daysOfLogin() == nil && !lead.paysPerUse)
    let keyed = try ServerStatus.parse(answer.replacingOccurrences(of: #""slot":4,"isLead":true,"#, with: #""slot":0,"isLead":true,"usesKey":true,"cost":{"today":0.58},"#)).accounts[1]
    #expect(keyed.paysPerUse && keyed.isLead && keyed.dollars(.today) == 0.58 && keyed.dollars(.all) == 0 && worker.dollars(.today) == 0 && keyed.limits(readAt: status.readAt).windows.isEmpty)
    #expect(throws: AccountError.self) { try ServerStatus.parse("Welcome!") }
    #expect(throws: AccountError.self) { try ServerStatus.parse(answer.replacingOccurrences(of: #""version":1"#, with: #""version":2"#)) }
}

@Test func onlyHostNamesReachSSH() {
    for host in ["build-box", "me@10.0.0.1", "a.b.ts.net"] { #expect(ServerStatus.isValidHost(host)) }
    for host in ["", "-oProxyCommand=x", "a b", "a;b", "a\nb", "$(x)"] { #expect(!ServerStatus.isValidHost(host)) }
    #expect(throws: AccountError.self) { try ServerStatus.read(host: "-oProxyCommand=touch /tmp/x") }
}

private func daily(_ workers: String, api: String = "{}", cost: String = "{}", today: String = "2027-01-01", read: Bool = true) throws -> ServerStatus {
    try ServerStatus.parse(answer.dropLast() + #","today":"\#(today)","apiRead":\#(read),"days":{"workers":\#(workers),"api":\#(api)},"apiCost":\#(cost),"unpriced":[]}"#)
}

private func history(_ workers: String, api: String = "{}", cost: String = "{}", into old: ServerHistory = ServerHistory()) throws -> ServerHistory {
    let status = try daily(workers, api: api, cost: cost)
    #expect(status.countsTowardTotal)
    var history = old
    history.merge(status)
    return history
}

private let istanbul: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
    return calendar
}()
private func noon(_ day: String) -> Date { ServerHistory.date(day, istanbul)!.addingTimeInterval(12 * 3600) }

@Test func serverDaysCountTowardEachPeriod() throws {
    let read = try history(#"{"a@x.com":{"2027-01-01":{"m":[1,2,3,4,1]},"2026-12-26":{"m":[10,0,0,0,1]}},"b@x.com":{"2026-12-25":{"m":[100,0,0,0,1]}}}"#,
                           api: #"{"2027-01-01":{"m":[0,5,0,0,1],"n":[0,7,0,0,1]},"2026-11-01":{"m":[1000,0,0,0,1]}}"#, cost: #"{"2027-01-01":2.5,"2026-11-01":1}"#)
    func workers(_ period: Period, _ day: String = "2027-01-01") -> Int { read.workers(period, now: noon(day), calendar: istanbul).total }
    #expect(workers(.today) == 10 && workers(.week) == 20 && workers(.month) == 120 && workers(.all) == 120)
    // An answer from yesterday must not count as today.
    #expect(workers(.today, "2027-01-02") == 0)
    #expect(read.api(.today, now: noon("2027-01-01"), calendar: istanbul).total == 12 && read.api(.month, now: noon("2027-01-01"), calendar: istanbul).total == 12)
    #expect(read.api(.all).total == 1012 && read.apiModels(.today, now: noon("2027-01-01"), calendar: istanbul).map(\.name) == ["n", "m"])
    #expect(read.cost(.today, now: noon("2027-01-01"), calendar: istanbul) == 2.5 && read.cost(.all) == 3.5)
    #expect(read.cost(on: ServerHistory.date("2026-11-01", istanbul)!, calendar: istanbul) == 1 && read.cost(on: ServerHistory.date("2026-11-02", istanbul)!, calendar: istanbul) == 0)
    #expect(read.chart(now: noon("2027-01-01"), calendar: istanbul).map(\.tokens.total) == [1000, 100, 10, 12, 10])
    let chart = read.chart(now: noon("2027-01-01"), calendar: istanbul, days: 14)
    #expect(chart.map(\.tokens.total) == [100, 10, 12, 10] && chart.last?.account == ServerHistory.workersID)
}

@Test func serverDaysAreKeptAndNeverCountedTwice() throws {
    let first = try history(#"{"a@x.com":{"2026-12-01":{"m":[9,0,0,0,1]},"2026-12-02":{"m":[5,0,0,0,1]}}}"#, api: #"{"2026-12-01":{"m":[8,0,0,0,1]}}"#, cost: #"{"2026-12-01":4}"#)
    // The server has dropped the first day and part of the second, and added one.
    let second = try history(#"{"a@x.com":{"2026-12-02":{"m":[3,0,0,0,1]},"2027-01-01":{"m":[1,0,0,0,1],"bad":[1]}}}"#, api: #"{"2026-12-01":{"m":[2,0,0,0,1]}}"#, cost: #"{"2026-12-01":1}"#, into: first)
    #expect(second.workers(.all).total == 15 && second.cost(.all) == 4)
    #expect(try history(#"{"a@x.com":{"2026-12-02":{"m":[5,0,0,0,1]}}}"#, into: second) == second)
    var old = second
    let withoutDays = try ServerStatus.parse(answer)
    old.merge(withoutDays)
    #expect(old == second && !withoutDays.countsTowardTotal)
}

@Test func archiveSurvivesAndIsNotOverwritten() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), file = folder.appendingPathComponent("sunucu.json")
    defer { try? FileManager.default.removeItem(at: folder) }
    var archive = try ServerArchive.load(from: file)
    archive.hosts["h"] = try history(#"{"a@x.com":{"2026-12-01":{"m":[9,0,0,0,1]}}}"#)
    try archive.save(to: file)
    #expect(try ServerArchive.load(from: file).hosts == archive.hosts)
    try Data("broken".utf8).write(to: file)
    #expect(try ServerArchive.load(from: file).hosts.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix("sunucu.okunamadi-") })
}

@Test func creditIsCountedDown() throws {
    let status = try daily("{}", cost: #"{"2026-12-31":0,"2027-01-01":10}"#)
    var before = ServerHistory()
    before.merge(status)
    let after = try history("{}", cost: #"{"2027-01-01":30,"2027-01-02":5}"#, into: before)
    let credit = try #require(APICredit(amount: 100, status: status, history: before))
    #expect(credit.left(before) == 100 && credit.left(after) == 75)
    // A price that became known later does not take the days before the entry off again.
    #expect(credit.left(try history("{}", cost: #"{"2026-12-31":50}"#, into: after)) == 75)
    let unread = try daily("{}", read: false), old = try ServerStatus.parse(answer)
    #expect(APICredit(amount: 1, status: unread, history: before) == nil && APICredit(amount: 1, status: old, history: before) == nil)
    for (text, value) in ["125.50": 125.5, "125,5": 125.5, "$1,250.50": 1250.5, "1.250,50": 1250.5, "1,250": 1250, "0.125": 0.125, "40": 40] { #expect(APICredit.amount(in: text) == value) }
    for text in ["", "-5", "abc", "5 EUR", "1e9"] { #expect(APICredit.amount(in: text) == nil) }
}
