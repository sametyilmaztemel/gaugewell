import AppKit
import SwiftUI
import UsageCore

/// `ClaudeManager --snapshot file.png [today|week|month|all|settings] [day=0]` draws the panel off screen, for checking the layout.
/// `day=1` opens yesterday's details in the chart.
@MainActor
enum Snapshot {
    static func run(to path: String, period: Period?, settings: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        if let period { UserDefaults.standard.setVolatileDomain(["panelPeriod": period.rawValue], forName: UserDefaults.argumentDomain) }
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
