import Charts
import SwiftUI
import UsageCore

struct PanelView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("panelPeriod") private var period = Period.today
    @AppStorage("sortsByUsage") private var sortsByUsage = false
    @AppStorage("showsChart") private var showsChart = true
    @AppStorage("showsProviders") private var showsProviders = true
    @AppStorage("showsProfiles") private var showsProfiles = true
    @State var showsSettings = false
    /// The day whose details are open in the chart from the start, for drawing them off screen.
    var chartDay: Date?
    @State private var expanded: String?
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Scrolls once the content is taller than the screen, so the footer stays reachable.
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(contentHeight, 80), (NSScreen.main?.visibleFrame.height ?? 800) - 90))
            Divider()
            FooterView(showsSettings: $showsSettings)
        }
        .padding(14)
        .frame(width: 360)
        .onAppear { model.refresh() }
    }

    @ViewBuilder private var content: some View {
        if let reading = model.reading {
            if let version = model.pendingUpdate { UpdateNotice(version: version) }
            if showsSettings { SettingsView() } else { usage(reading) }
            ForEach([reading.error, model.archiveProblem, model.accountProblem, model.loginNotice, model.notice].compactMap { $0 }, id: \.self) { message in
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack { ProgressView().controlSize(.small); Text("Reading your history for the first time…") }
                .frame(maxWidth: .infinity, minHeight: 80)
        }
    }

    @ViewBuilder private func usage(_ reading: Reading) -> some View {
        header
        Picker("Period", selection: $period) {
            ForEach(Period.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        accounts(model.summary)
        if showsChart { UsageChart(allDays: model.summary.days + model.serverHistory.chart(), accounts: model.accounts, selected: chartDay).zIndex(1) }
        if !model.serverHost.isEmpty { ServerView(period: period); APIView(period: period) }
        // A sign-in in progress has its cancel button here.
        if showsProviders || model.pendingLogin != nil { ProvidersView() }
        // The update notice points to this section.
        if showsProfiles || model.pendingUpdate != nil || model.desktopStage != nil || model.versionNotice != nil { ProfilesView(profiles: reading.profiles) }
    }

    private var header: some View {
        let total = model.total(period), history = model.serverHistory
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.tokens(total.total)).font(.system(size: 28, weight: .semibold, design: .rounded))
                Text("tokens").foregroundStyle(.secondary)
                Spacer()
                if model.isScanning { ProgressView().controlSize(.mini) }
            }
            Text("New \(Format.tokens(total.fresh)) · From cache \(Format.tokens(total.cacheRead))")
                .font(.caption).foregroundStyle(.secondary)
                .help("New: input, output and first writes to the cache. From cache: conversation history that is read again every turn.")
            if !model.serverHost.isEmpty {
                Text("Mac \(Format.tokens(model.summary.total(period).total)) · Workers \(Format.tokens(history.workers(period).total)) · API \(Format.tokens(history.api(period).total))")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("The parts of the total. Mac: the accounts below. Workers: the accounts on the server. API: what the API key used.")
            }
        }
    }

    private func accounts(_ summary: Summary) -> some View {
        let usage = summary.accounts[period] ?? [:]
        let largest = max(usage.values.map(\.total).max() ?? 0, 1)
        return VStack(spacing: 8) {
            let shown = model.accounts.filter { $0 != Summary.unknown || usage[$0] != nil }
            let rows = sortsByUsage ? shown.sorted { (usage[$0]?.total ?? 0, $1) > (usage[$1]?.total ?? 0, $0) } : shown
            if rows.isEmpty { Text("No accounts to show. Add or restore one in Settings (⌘,).").font(.caption).foregroundStyle(.secondary) }
            ForEach(rows, id: \.self) { account in
                let tokens = usage[account] ?? Tokens()
                AccountRow(account: account, tokens: tokens, share: Double(tokens.total) / Double(largest),
                           color: UsageChart.color(model.position(account), account: account),
                           models: summary.models[period]?[account] ?? [:],
                           isExpanded: expanded == account) {
                    expanded = expanded == account ? nil : account
                }
            }
        }
    }
}

struct AccountRow: View {
    @Environment(AppModel.self) private var model
    let account: String
    let tokens: Tokens
    let share: Double
    let color: Color
    let models: [String: Tokens]
    let isExpanded: Bool
    let toggle: () -> Void
    @State private var draft = ""
    @State private var isRenaming = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isRenaming {
                TextField(model.canSetEmail(account) ? "Email or name" : "Account name", text: $draft)
                    .textFieldStyle(.roundedBorder).focused($focused)
                    .onSubmit(save).onExitCommand { isRenaming = false }
                    .onChange(of: focused) { _, now in
                        // A half-typed email must not be saved by clicking elsewhere.
                        if !now, isRenaming { if draft.contains("@") { isRenaming = false } else { save() } }
                    }
            } else {
                Button(action: toggle) {
                    HStack {
                        Circle().fill(color).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(model.name(account)).lineLimit(1).truncationMode(.middle)
                            if let email = model.email(account) {
                                Text(email).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Spacer()
                        Text(Format.tokens(tokens.total)).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if account != Summary.unknown {
                        Button("Rename…", action: rename)
                        if account.contains("@") { Button("Copy Email") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(account, forType: .string) } }
                    }
                }
            }
            LevelBar(value: share, color: color)
            if account != Summary.unknown { limits }
            if isExpanded { details }
        }
    }

    @ViewBuilder private var limits: some View {
        let linked = model.linkedClaude(account)
        VStack(alignment: .leading, spacing: 4) {
            if let reading = model.desktopLimits(account) { ReadingView(reading: reading) }
            ForEach(linked) { LinkedLimitsView(account: $0, showsPlan: linked.count > 1) }
            if linked.isEmpty {
                if model.isUnnamed(account), !isRenaming {
                    Button("Enter its email…", action: rename).buttonStyle(.link).font(.caption)
                        .help("The email is unknown because this account has sent no message yet. It appears by itself after the first message or a sign-in.")
                }
                Button("Sign in for live limits…") { model.signIn(.claude, email: account.contains("@") ? account : nil) }
                    .buttonStyle(.link).font(.caption).disabled(model.pendingLogin != nil)
            }
        }
        .padding(.leading, 16)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            line("Output", tokens.output)
            line("Input", tokens.input)
            line("Cache writes", tokens.cacheWrite)
            line("Cache reads", tokens.cacheRead)
            if !models.isEmpty { Divider() }
            ForEach(models.sorted { $0.value.total > $1.value.total }, id: \.key) { line(Format.model($0.key), $0.value.total) }
            if account != Summary.unknown {
                Button("Rename…", action: rename).buttonStyle(.link)
            } else {
                Text("Sessions whose records do not name an account.").foregroundStyle(.tertiary)
            }
        }
        .font(.caption).foregroundStyle(.secondary).padding(.leading, 16)
    }

    private func line(_ title: String, _ count: Int) -> some View {
        HStack { Text(title); Spacer(); Text(Format.tokens(count)).monospacedDigit() }
    }

    private func rename() {
        draft = model.names[account] ?? ""
        isRenaming = true
        focused = true
    }

    private func save() {
        model.rename(account, to: draft)
        isRenaming = false
    }
}

struct LevelBar: View {
    let value: Double
    let color: Color
    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: space.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

struct UsageChart: View {
    @Environment(AppModel.self) private var model
    /// Every day the longest range can show.
    let allDays: [DayUsage]
    let accounts: [String]
    @AppStorage("chartRange") private var range = ChartRange.twoWeeks
    /// The day under the pointer.
    @State var selected: Date?
    @State private var popupSize = CGSize.zero

    private var series: [String] { accounts + [ServerHistory.workersID, ServerHistory.apiID] }

    static func color(_ index: Int, account: String) -> Color {
        account == Summary.unknown ? .gray : account == ServerHistory.workersID ? .brown : account == ServerHistory.apiID ? .mint : Format.palette[index % Format.palette.count]
    }

    var body: some View {
        let start = range.start(), days = allDays.filter { $0.day >= start }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Menu(range.title) {
                    Picker("Chart range", selection: $range) { ForEach(ChartRange.allCases) { Text($0.title).tag($0) } }
                        .pickerStyle(.inline).labelsHidden()
                }
                .menuStyle(.borderlessButton).controlSize(.small).fixedSize().accessibilityLabel("Chart range")
                Spacer()
                Text(Format.tokens(days.reduce(0) { $0 + $1.tokens.total })).monospacedDigit().help("Total of the days in the chart")
            }
            .font(.caption).foregroundStyle(.secondary)
            Chart(days) { day in
                BarMark(x: .value("Day", day.day, unit: .day), y: .value("Tokens", day.tokens.total))
                    .foregroundStyle(by: .value("Account", day.account))
                    .opacity(selected == nil || selected == day.day ? 1 : 0.4)
            }
            .chartForegroundStyleScale(domain: series, range: series.map { Self.color(model.position($0), account: $0) })
            .chartLegend(.hidden)
            .chartXScale(domain: start...Self.tomorrow())
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: range.step)) { AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Format.locale)) }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel { if let count = value.as(Double.self) { Text(Format.tokens(Int(count))) } }
                }
            }
            .chartOverlay { chart in
                GeometryReader { space in
                    if let plot = chart.plotFrame.map({ space[$0] }) {
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let point): selected = day(at: point.x - plot.minX, in: plot, chart)
                                case .ended: selected = nil
                                }
                            }
                        if let selected, let middle = middle(of: selected, chart) {
                            // Above the bars, so that they stay visible, and never past the panel's sides.
                            DayPopup(day: selected, usage: days.filter { $0.day == selected })
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { popupSize = $0 }
                                .offset(x: min(max(plot.minX + middle - popupSize.width / 2, 0), max(space.size.width - popupSize.width, 0)), y: -popupSize.height - 4)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
            .frame(height: 90)
        }
    }

    private func day(at x: CGFloat, in plot: CGRect, _ chart: ChartProxy) -> Date? {
        guard x >= 0, x < plot.width, let date: Date = chart.value(atX: x) else { return nil }
        return Calendar.current.startOfDay(for: date)
    }

    private func middle(of day: Date, _ chart: ChartProxy) -> CGFloat? {
        guard let start = chart.position(forX: day), let next = Calendar.current.date(byAdding: .day, value: 1, to: day),
              let end = chart.position(forX: next) else { return nil }
        return (start + end) / 2
    }

    private static func tomorrow() -> Date {
        let today = Calendar.current.startOfDay(for: Date())
        return Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today
    }
}

/// What each account, the workers and the API used on one day.
struct DayPopup: View {
    @Environment(AppModel.self) private var model
    let day: Date
    let usage: [DayUsage]

    var body: some View {
        let total = usage.reduce(into: Tokens()) { $0 += $1.tokens }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Format.locale)))
                Spacer()
                Text(Format.tokens(total.total)).monospacedDigit()
            }
            .fontWeight(.semibold)
            if usage.isEmpty { Text("No use").foregroundStyle(.secondary) } else {
                Text("New \(Format.tokens(total.fresh)) · From cache \(Format.tokens(total.cacheRead))").foregroundStyle(.secondary)
                Divider()
                ForEach(usage.sorted { ($0.tokens.total, $1.account) > ($1.tokens.total, $0.account) }) { row in
                    HStack(spacing: 6) {
                        Circle().fill(UsageChart.color(model.position(row.account), account: row.account)).frame(width: 6, height: 6)
                        Text(name(row.account)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(Format.tokens(row.tokens.total)).monospacedDigit()
                    }
                }
            }
        }
        .font(.caption).padding(8).frame(width: 240)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
    }

    private func name(_ account: String) -> String {
        switch account {
        case ServerHistory.workersID: "Workers"
        case ServerHistory.apiID: "API · about \(Format.dollars(model.serverHistory.cost(on: day)))"
        default: model.name(account)
        }
    }
}

struct ReadingView: View {
    let reading: LimitReading
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(reading.current()) { WindowRow(title: $0.title, window: $0.window) }
            ForEach(reading.amounts) { amount in
                HStack {
                    Text(amount.title).foregroundStyle(.secondary)
                    Spacer()
                    Text(Format.amount(amount.value, amount.currency)).monospacedDigit()
                }
                .font(.caption)
            }
            // Older than two reads: the number may have moved since.
            if !reading.current().isEmpty || !reading.amounts.isEmpty, Date().timeIntervalSince(reading.readAt) > 2 * AccountCenter.interval {
                Text("Read \(Format.ago(reading.readAt))").font(.caption2).foregroundStyle(.orange)
            }
        }
    }
}

struct LinkedLimitsView: View {
    @Environment(AppModel.self) private var model
    let account: LinkedAccount
    let showsPlan: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showsPlan { Text([account.organization, account.reading?.plan].compactMap { $0 }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary) }
            if let reading = account.reading { ReadingView(reading: reading) }
            if let error = account.error {
                HStack {
                    Text(error).foregroundStyle(.orange).lineLimit(2)
                    Spacer()
                    if account.needsLogin, !account.kind.usesKey {
                        Button("Sign In…") { model.signIn(account.kind, email: account.kind == .claude ? account.name : nil) }
                            .buttonStyle(.link).disabled(model.pendingLogin != nil)
                    }
                }
                .font(.caption)
            }
        }
        .contentShape(Rectangle())
        .contextMenu { Button("Sign Out") { model.signOut(account) }.disabled(model.pendingLogin != nil) }
    }
}

struct WindowRow: View {
    let title: String
    let window: UsageWindow

    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary).lineLimit(1).frame(width: 64, alignment: .leading).help(title)
            LevelBar(value: window.remaining / 100, color: color)
            Text("\(Int(window.remaining.rounded(.down)))% left").monospacedDigit().frame(width: 66, alignment: .trailing)
            if let resets = window.resetsAt {
                Text(Format.until(resets)).foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            }
        }
        .font(.caption)
        .help(isFast ? "At this pace the limit runs out before it resets." : "")
        .accessibilityElement(children: .combine)
    }

    private var isFast: Bool {
        guard let resets = window.resetsAt, let duration = window.duration else { return false }
        return Pace.evaluate(used: window.used, limit: 100, resetsAt: resets, periodDuration: duration)?.status == .behind
    }

    private var color: Color { window.remaining <= 10 ? .red : isFast ? .orange : .green }
}

/// The menu that adds an account, with whatever the chosen kind needs next.
struct AddAccountView: View {
    @Environment(AppModel.self) private var model
    let title: String
    @State private var keyKind: ProviderKind?
    @State private var key = ""
    @State private var isChecking = false

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Menu("Add Account") {
                ForEach(ProviderKind.allCases) { kind in
                    Button(kind.usesKey ? "\(kind.title) (API key)" : kind.title) {
                        if kind.usesKey { key = ""; keyKind = kind } else { model.signIn(kind) }
                    }
                }
            }
            .menuStyle(.borderlessButton).fixedSize().disabled(model.isBusy)
        }
        if let pending = model.pendingLogin {
            HStack {
                ProgressView().controlSize(.mini)
                Text("Waiting for the \(pending.title) sign-in in your browser…")
                Spacer()
                Button("Cancel") { model.cancelSignIn() }.buttonStyle(.link)
            }
            .font(.caption)
        }
        if let keyKind { keyField(keyKind) }
    }

    private func keyField(_ kind: ProviderKind) -> some View {
        HStack {
            SecureField("\(kind.title) API key", text: $key).textFieldStyle(.roundedBorder).onSubmit { add(kind) }
            Button("Add") { add(kind) }.disabled(key.isEmpty || isChecking || model.pendingLogin != nil)
            Button("Cancel") { key = ""; keyKind = nil }
        }
        .controlSize(.small)
    }

    private func add(_ kind: ProviderKind) {
        guard !key.isEmpty, !isChecking, model.pendingLogin == nil else { return }
        isChecking = true
        Task {
            if await model.addKey(kind, key: key) { key = ""; keyKind = nil }
            isChecking = false
        }
    }
}

struct ProvidersView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AddAccountView(title: "Other providers").foregroundStyle(.secondary)
            if model.otherAccounts.isEmpty { Text("None yet").foregroundStyle(.tertiary) }
            ForEach(model.otherAccounts) { account in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(account.name == account.kind.title ? account.name : account.kind.usesKey ? account.name : "\(account.kind.title) · \(account.name)")
                            .lineLimit(1).truncationMode(.middle)
                        if let plan = account.reading?.plan { Text(plan).foregroundStyle(.secondary) }
                    }
                    LinkedLimitsView(account: account, showsPlan: false)
                }
            }
        }
        .font(.caption)
    }
}

struct UpdateNotice: View {
    let version: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Claude \(version) is ready to install").fontWeight(.medium)
                Text("Until it is installed, idle windows may close by themselves. Update from Profiles below.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct ProfilesView: View {
    private enum Action { case close, update }
    private struct Request { var profile: Int; var action: Action }

    @Environment(AppModel.self) private var model
    let profiles: [Profile]
    @State private var request: Request?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Profiles").foregroundStyle(.secondary)
                Spacer()
                Button(model.isCheckingVersion ? "Checking…" : "Check for Updates") { model.checkVersion() }
                    .buttonStyle(.link).disabled(model.isCheckingVersion || model.desktopStage != nil)
            }
            .font(.caption)
            if let stage = model.desktopStage {
                HStack { ProgressView().controlSize(.mini); Text(stage) }.font(.caption)
            } else if let notice = model.versionNotice {
                HStack(alignment: .top) {
                    Text(notice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { model.dismissVersionNotice() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel("Dismiss")
                }
                .font(.caption)
            }
            ForEach(profiles) { profile in
                row(profile)
                if let request, request.profile == profile.id, profile.isRunning, model.desktopStage == nil { confirmation(profile, request.action) }
            }
        }
    }

    private func row(_ profile: Profile) -> some View {
        HStack(spacing: 6) {
            Circle().fill(profile.isRunning ? Color.green : Color.secondary.opacity(0.3)).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(profile.label)
                Text(profile.currentAccount.map(model.name) ?? "Not signed in").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .font(.caption2)
                if let version = profile.runningVersion {
                    Text(canUpdate(profile) ? "\(version) · update available" : version)
                        .font(.caption2).foregroundStyle(canUpdate(profile) ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                }
            }
            Spacer()
            Group {
                if canUpdate(profile) { Button("Update") { request = Request(profile: profile.id, action: .update) } }
                if profile.isRunning { Button("Close") { request = Request(profile: profile.id, action: .close) } }
                else { Button("Open") { model.open(profile) }.disabled(!ManagerCommand.isInstalled) }
            }
            .controlSize(.small).disabled(model.desktopStage != nil)
        }
    }

    private func canUpdate(_ profile: Profile) -> Bool {
        profile.isRunning && ManagerCommand.isInstalled && (model.pendingUpdate != nil || model.needsRestart(profile))
    }

    private func confirmation(_ profile: Profile, _ action: Action) -> some View {
        let updatesAll = action == .update && !model.needsRestart(profile)
        let open = profiles.filter(\.isRunning).map(\.label).joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 6) {
            Text(action == .close ? "Close \(profile.label)?" : updatesAll ? "Update Claude?" : "Restart \(profile.label)?").fontWeight(.medium)
            Text((updatesAll ? "All profiles share one app, so all of these close and reopen: \(open). " : "") + "Work still running in them may be cut off.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(action == .close ? "Close" : "Update") {
                    request = nil
                    if action == .close { model.close(profile) } else { model.update(profile) }
                }
                Button("Cancel") { request = nil }
            }
            .controlSize(.small)
        }
        .font(.caption).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct FooterView: View {
    @Environment(AppModel.self) private var model
    @Binding var showsSettings: Bool

    var body: some View {
        HStack(spacing: 12) {
            if showsSettings {
                Button { showsSettings = false } label: { Label("Back", systemImage: "chevron.left") }
                    .keyboardShortcut(.cancelAction)
            } else if let scanned = model.reading?.scannedAt {
                Text("Updated \(scanned.formatted(.dateTime.hour().minute().locale(Format.locale)))").font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            Button { model.refresh(limits: true) } label: { Image(systemName: "arrow.clockwise") }
                .keyboardShortcut("r").help("Refresh (⌘R)").accessibilityLabel("Refresh")
            Button { showsSettings.toggle() } label: { Image(systemName: showsSettings ? "gearshape.fill" : "gearshape") }
                .keyboardShortcut(",").help("Settings (⌘,)").accessibilityLabel("Settings")
        }
        .buttonStyle(.borderless)
    }
}
