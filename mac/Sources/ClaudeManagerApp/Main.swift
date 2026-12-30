import SwiftUI
import UsageCore

@main
enum Main {
    // Not async: AppKit's run loop must not start inside a main-queue job.
    static func main() {
        if CommandLine.arguments.contains("--json") {
            let done = DispatchSemaphore(value: 0)
            Task.detached { await Report.print(); done.signal() }
            done.wait()
        } else if let flag = CommandLine.arguments.firstIndex(of: "--add-claude") {
            let emails = Array(CommandLine.arguments.dropFirst(flag + 1)), done = DispatchSemaphore(value: 0)
            Task.detached {
                do { try await AccountCenter().addPlaceholders(.claude, emails: emails) }
                catch { print(error.localizedDescription) }
                done.signal()
            }
            done.wait()
        } else if let flag = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > flag + 1 {
            let period = CommandLine.arguments.dropFirst(flag + 2).first.flatMap(Period.init(rawValue:))
            let settings = CommandLine.arguments.contains("settings")
            MainActor.assumeIsolated { Snapshot.run(to: CommandLine.arguments[flag + 1], period: period, settings: settings) }
        } else {
            ClaudeManagerApp.main()
        }
    }
}

struct ClaudeManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            PanelView().environment(delegate.model)
        } label: {
            MenuBarLabel().environment(delegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Closed Claude profiles would never come back.
        guard model.desktopStage == nil else {
            model.notice = "You can quit once the Claude profiles are open again."
            return .terminateCancel
        }
        model.cancelSignIn()
        // The first scan holds the engine for a while and has nothing to save yet.
        guard model.reading != nil else { return .terminateNow }
        var replied = false
        let reply = { @MainActor in
            guard !replied else { return }
            replied = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task { await model.flush(); reply() }
        Task { try? await Task.sleep(for: .seconds(2)); reply() }
        return .terminateLater
    }
}

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @AppStorage("menuBarPeriod") private var period = "today"

    var body: some View {
        Image(systemName: model.pendingUpdate == nil ? "chart.bar.fill" : "arrow.down.circle.fill")
            .accessibilityLabel(model.pendingUpdate == nil ? "Claude Manager" : "Claude Manager, a Claude update is waiting")
        if period == "limit" {
            if let left = model.lowestRemaining { Text("\(Int(left.rounded(.down)))%") }
        } else if model.reading != nil, let period = Period(rawValue: period) {
            Text(Format.tokens(model.summary.total(period).total))
        }
    }
}
