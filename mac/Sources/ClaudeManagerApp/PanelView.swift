import Charts
import ServiceManagement
import SwiftUI
import UsageCore

struct PanelView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("panelPeriod") private var period = Period.today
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
            FooterView()
        }
        .padding(14)
        .frame(width: 360)
        .onAppear { model.refresh() }
    }

    @ViewBuilder private var content: some View {
        if let reading = model.reading {
            header(reading)
            Picker("Dönem", selection: $period) {
                ForEach(Period.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            accounts(reading.summary)
            UsageChart(days: reading.summary.days, accounts: model.accounts)
            if !model.limits.isEmpty { LiveLimitsView(limits: model.limits) }
            ProfilesView(profiles: reading.profiles)
            ForEach([reading.error, model.notice].compactMap { $0 }, id: \.self) { message in
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack { ProgressView().controlSize(.small); Text("Kayıtlar ilk kez okunuyor…") }
                .frame(maxWidth: .infinity, minHeight: 80)
        }
    }

    private func header(_ reading: Reading) -> some View {
        let total = reading.summary.total(period)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.tokens(total.total)).font(.system(size: 28, weight: .semibold, design: .rounded))
                Text("token").foregroundStyle(.secondary)
                Spacer()
                if model.isScanning { ProgressView().controlSize(.mini) }
            }
            Text("Yeni \(Format.tokens(total.fresh)) · Önbellekten \(Format.tokens(total.cacheRead))")
                .font(.caption).foregroundStyle(.secondary)
                .help("Yeni: girdi, çıktı ve önbelleğe ilk kez yazılan. Önbellekten: her turda yeniden okunan konuşma geçmişi.")
        }
    }

    private func accounts(_ summary: Summary) -> some View {
        let usage = summary.accounts[period] ?? [:]
        let largest = max(usage.values.map(\.total).max() ?? 0, 1)
        return VStack(spacing: 8) {
            ForEach(Array(model.accounts.enumerated()), id: \.element) { index, account in
                let tokens = usage[account] ?? Tokens()
                AccountRow(account: account, tokens: tokens, share: Double(tokens.total) / Double(largest),
                           color: UsageChart.color(index, account: account),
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
                TextField("Hesap adı", text: $draft)
                    .textFieldStyle(.roundedBorder).focused($focused)
                    .onSubmit(save).onExitCommand { isRenaming = false }
                    .onChange(of: focused) { _, now in if !now, isRenaming { save() } }
            } else {
                Button(action: toggle) {
                    HStack {
                        Circle().fill(color).frame(width: 8, height: 8)
                        Text(model.name(account)).lineLimit(1)
                        Spacer()
                        Text(Format.tokens(tokens.total)).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { if account != Summary.unknown { Button("Adını değiştir…", action: rename) } }
            }
            LevelBar(value: share, color: color)
            if isExpanded { details }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            line("Çıktı", tokens.output)
            line("Girdi", tokens.input)
            line("Önbelleğe yazılan", tokens.cacheWrite)
            line("Önbellekten okunan", tokens.cacheRead)
            if !models.isEmpty { Divider() }
            ForEach(models.sorted { $0.value.total > $1.value.total }, id: \.key) { line(Format.model($0.key), $0.value.total) }
            if account != Summary.unknown {
                Button("Adını değiştir…", action: rename).buttonStyle(.link)
            } else {
                Text("Masaüstündeki oturumu silinmiş ya da terminalden açılmış kayıtlar.").foregroundStyle(.tertiary)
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
        model.names[account] = draft.trimmingCharacters(in: .whitespacesAndNewlines)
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
    let days: [DayUsage]
    let accounts: [String]

    static func color(_ index: Int, account: String) -> Color {
        account == Summary.unknown ? .gray : Format.palette[index % Format.palette.count]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Son 14 gün").font(.caption).foregroundStyle(.secondary)
            Chart(days) { day in
                BarMark(x: .value("Gün", day.day, unit: .day), y: .value("Token", day.tokens.total))
                    .foregroundStyle(by: .value("Hesap", day.account))
            }
            .chartForegroundStyleScale(domain: accounts, range: accounts.enumerated().map { Self.color($0.offset, account: $0.element) })
            .chartLegend(.hidden)
            .chartXScale(domain: Self.range())
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 3)) { AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(Format.locale)) }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel { if let count = value.as(Double.self) { Text(Format.tokens(Int(count))) } }
                }
            }
            .frame(height: 90)
        }
    }

    private static func range() -> ClosedRange<Date> {
        let today = Calendar.current.startOfDay(for: Date())
        let start = Calendar.current.date(byAdding: .day, value: -13, to: today) ?? today
        return start...(Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today)
    }
}

struct LiveLimitsView: View {
    let limits: [LiveLimit]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Limitler (OpenUsage)").font(.caption).foregroundStyle(.secondary)
            ForEach(limits) { limit in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(limit.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if limit.isStale, let fetched = limit.fetchedAt {
                            Text(Format.ago(fetched)).foregroundStyle(.orange)
                        }
                    }
                    if let window = limit.session { row("5 saat", window) }
                    if let window = limit.weekly { row("Hafta", window) }
                }
                .font(.caption)
            }
        }
    }

    private func row(_ title: String, _ window: LiveLimit.Window) -> some View {
        let pace = window.resetsAt.flatMap { reset in
            window.duration.flatMap { Pace.evaluate(used: window.used, limit: 100, resetsAt: reset, periodDuration: $0) }
        }
        let isFast = pace?.status == .behind
        return HStack(spacing: 6) {
            Text(title).frame(width: 40, alignment: .leading).foregroundStyle(.secondary)
            LevelBar(value: window.used / 100, color: window.used >= 90 ? .red : isFast ? .orange : .green)
            Text("%\(Int(window.used.rounded()))").monospacedDigit().frame(width: 36, alignment: .trailing)
        }
        .help(isFast ? "Bu hızla giderse limit, yenilenmeden önce dolar." : "")
    }
}

struct ProfilesView: View {
    @Environment(AppModel.self) private var model
    let profiles: [Profile]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Profiller").font(.caption).foregroundStyle(.secondary)
            ForEach(profiles) { profile in
                HStack {
                    Circle().fill(profile.isRunning ? Color.green : Color.secondary.opacity(0.3)).frame(width: 6, height: 6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(profile.label)
                        Text(subtitle(profile)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("Aç") { model.open(profile) }
                        .controlSize(.small).disabled(profile.isRunning || !ManagerCommand.isInstalled)
                        .help(profile.isRunning ? "Zaten açık" : "claude-manager open \(profile.id)")
                }
            }
        }
    }

    /// Claude records these percentages now and then, so the age is part of the reading.
    private func subtitle(_ profile: Profile) -> String {
        var parts = [profile.currentAccount.map(model.name) ?? "Giriş yapılmamış"]
        if let limits = profile.limits, let weekly = limits.weekly, Date().timeIntervalSince(limits.time) < 7 * 86_400 {
            parts.append("haftalık %\(Int(weekly.rounded())), \(Format.ago(limits.time))")
        }
        return parts.joined(separator: " · ")
    }
}

struct FooterView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("menuBarPeriod") private var menuBarPeriod = "today"
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        HStack {
            if let scanned = model.reading?.scannedAt {
                Text("Güncellendi \(scanned.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            Menu {
                Picker("Menü çubuğunda", selection: $menuBarPeriod) {
                    ForEach([Period.today, .week, .month]) { Text($0.title).tag($0.rawValue) }
                    Text("Yalnızca simge").tag("none")
                }
                Toggle("Girişte aç", isOn: Binding(get: { opensAtLogin }, set: setLogin))
                Button("Yenile") { model.refresh() }
                Button("SSH ayarlarını eşitle") { model.syncSSH() }.disabled(!ManagerCommand.isInstalled)
                Divider()
                Button("Çık") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Ayarlar")
        }
        .onAppear { opensAtLogin = SMAppService.mainApp.status == .enabled }
    }

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { model.notice = "Girişte açma ayarı değişmedi: \(error.localizedDescription)" }
        if enabled, SMAppService.mainApp.status == .requiresApproval {
            model.notice = "Sistem Ayarları › Genel › Oturum Açma Öğeleri bölümünden izin ver."
            SMAppService.openSystemSettingsLoginItems()
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}
