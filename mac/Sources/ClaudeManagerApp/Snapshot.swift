import AppKit
import SwiftUI
import UsageCore

/// `ClaudeManager --snapshot file.png [today|week|month|all|settings] [day=0] [range=14]` draws the panel off screen, for checking the layout.
/// `day=1` opens yesterday's details in the chart, `range=90` shows that many days.
@MainActor
enum Snapshot {
    static func run(to path: String, period: Period?, settings: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        var settingsForNow = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        if let period { settingsForNow["panelPeriod"] = period.rawValue }
        if let range = CommandLine.arguments.first(where: { $0.hasPrefix("range=") }).flatMap({ Int($0.dropFirst(6)) }) { settingsForNow["chartRange"] = range }
        UserDefaults.standard.setVolatileDomain(settingsForNow, forName: UserDefaults.argumentDomain)
        let day = CommandLine.arguments.first { $0.hasPrefix("day=") }.flatMap { Int($0.dropFirst(4)) }
            .flatMap { Calendar.current.date(byAdding: .day, value: -$0, to: Calendar.current.startOfDay(for: Date())) }
        let model = AppModel()
        model.start()
        let host = NSHostingView(rootView: PanelView(showsSettings: settings, chartDay: day).environment(model).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 360, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard model.reading != nil, !model.isScanning, !model.isReadingServerNow else { return }
                timer.invalidate()
                window.setContentSize(host.fittingSize)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: image)
                        try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                    exit(0)
                }
            }
        }
        app.run()
    }
}
