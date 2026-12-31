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
