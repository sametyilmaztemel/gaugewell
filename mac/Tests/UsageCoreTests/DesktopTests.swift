import Foundation
import Testing
@testable import UsageCore

/// Claude Desktop with its installer. Time passes only in `pause`.
private final class FakeDesktop: @unchecked Sendable {
    private let lock = NSLock()
    private var open: [Int: pid_t] = [1: 10, 2: 20]
    private var version = "1.0"
    private var closedFor = 0.0
    private var log: [String] = []
    var refuses: Set<pid_t> = []
    var installs = true
    var broken: Set<Int> = []
    var opened: [String] { lock.withLock { log } }
    var running: [Int] { lock.withLock { open.keys.sorted() } }

    var control: DesktopControl {
        DesktopControl(
            instances: { self.lock.withLock { self.open.mapValues { [$0] } } },
            quit: { pid in self.lock.withLock { if !self.refuses.contains(pid) { self.open = self.open.filter { $0.value != pid } } } },
            installed: { self.lock.withLock { self.version } },
            open: { id in self.lock.withLock { self.log.append("open \(id) at \(self.version)"); guard !self.broken.contains(id) else { return false }; self.open[id] = pid_t(100 + id); return true } },
            pause: { seconds in self.lock.withLock {
                guard self.open.isEmpty, self.installs, self.version == "1.0" else { return }
                self.closedFor += seconds
                // The installer starts the main profile when it is done.
                if self.closedFor >= 5 { self.version = "2.0"; self.open[1] = 50 }
            } })
    }
}

@Test func updateClosesInstallsAndReopens() async {
    let desktop = FakeDesktop()
    #expect(await desktop.control.update(to: "2.0", agreed: [1, 2]) { _ in } == .init(outcome: .done))
    // The main profile was started by the installer, so only the other one is opened.
    #expect(desktop.opened == ["open 2 at 2.0"] && desktop.running == [1, 2])
}

@Test func updateStopsWhenAProfileStaysOpen() async {
    let desktop = FakeDesktop()
    desktop.refuses = [20]
    #expect(await desktop.control.update(to: "2.0", agreed: [1, 2]) { _ in } == .init(outcome: .stillOpen([2])))
    #expect(desktop.opened == ["open 1 at 1.0"] && desktop.running == [1, 2])
}

@Test func profilesComeBackWhenNothingIsInstalled() async {
    let desktop = FakeDesktop()
    desktop.installs = false
    #expect(await desktop.control.update(to: "2.0", agreed: [1, 2]) { _ in } == .init(outcome: .notInstalled))
    #expect(desktop.running == [1, 2])
}

@Test func profilesThatDoNotComeBackAreNamed() async {
    let desktop = FakeDesktop()
    desktop.installs = false
    desktop.broken = [2]
    #expect(await desktop.control.update(to: "2.0", agreed: [1, 2]) { _ in } == .init(outcome: .notInstalled, unopened: [2]))
}

@Test func nothingClosesWhenMoreIsOpenThanAgreed() async {
    let desktop = FakeDesktop()
    #expect(await desktop.control.update(to: "2.0", agreed: [1]) { _ in } == .init(outcome: .changed))
    #expect(desktop.running == [1, 2])
    #expect(desktop.opened.isEmpty)
}

@Test func closeAndRestartTouchOneProfile() async {
    let desktop = FakeDesktop()
    #expect(await desktop.control.close([2]).isEmpty)
    #expect(desktop.running == [1])
    #expect(await desktop.control.restart(1) { _ in } == .init(outcome: .done))
    #expect(desktop.opened == ["open 1 at 1.0"])
}

@Test func releaseNumberIsChecked() {
    #expect(LatestRelease.parse(Data(#"{"currentRelease":"20.10192.1","releases":[]}"#.utf8)) == "20.10192.1")
    #expect(LatestRelease.parse(Data(#"{"currentRelease":"<b>x</b>"}"#.utf8)) == nil)
}
