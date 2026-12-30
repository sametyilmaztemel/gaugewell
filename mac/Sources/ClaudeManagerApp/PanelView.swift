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
            ProvidersView(providers: model.otherProviders)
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
            let rows = Array(model.accounts.enumerated()).filter { $0.element != Summary.unknown || usage[$0.element] != nil }
            ForEach(rows, id: \.element) { index, account in
                let tokens = usage[account] ?? Tokens()
                AccountRow(account: account, tokens: tokens, share: Double(tokens.total) / Double(largest),
                           color: UsageChart.color(index, account: account),
                           models: summary.models[period]?[account] ?? [:], limits: model.limits(account),
                           isExpanded: expanded == account) {
                    expanded = expanded == account ? nil : account
                }
            }
            if model.accountsWithoutLiveLimits > 0 {
                HStack {
                    Text("\(model.accountsWithoutLiveLimits) hesabın canlı limiti yok").foregroundStyle(.secondary)
                    Spacer()
                    Button(OpenUsage.isInstalled ? "OpenUsage'da giriş yap…" : "OpenUsage'ı indir…") { model.openOpenUsage() }.buttonStyle(.link)
                }
                .font(.caption)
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
    let limits: [AccountLimits]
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
                .contextMenu { if account != Summary.unknown { Button("Adını değiştir…", action: rename) } }
            }
            LevelBar(value: share, color: color)
            ForEach(limits) { LimitsView(limits: $0, showsPlan: limits.count > 1) }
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
                Text("Hangi hesapla açıldığı kayıtta yazmayan oturumlar.").foregroundStyle(.tertiary)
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

struct LimitsView: View {
    let limits: AccountLimits
    let showsPlan: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showsPlan, let plan = limits.plan { Text(plan).font(.caption2).foregroundStyle(.secondary) }
            if let window = limits.session { WindowRow(title: "5 saat", window: window) }
            if let window = limits.weekly { WindowRow(title: "Hafta", window: window) }
            // Older than two OpenUsage refreshes: the number may have moved since.
            if Date().timeIntervalSince(limits.readAt) > 600 {
                Text("\(Format.ago(limits.readAt)) okundu").font(.caption2).foregroundStyle(.orange)
            }
        }
        .padding(.leading, 16)
    }
}

struct WindowRow: View {
    let title: String
    let window: UsageWindow

    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary).lineLimit(1).frame(width: 64, alignment: .leading).help(title)
            LevelBar(value: window.remaining / 100, color: color)
            Text("%\(Int(window.remaining.rounded(.down))) kaldı").monospacedDigit().frame(width: 66, alignment: .trailing)
            if let resets = window.resetsAt {
                Text(Format.until(resets)).foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            }
        }
        .font(.caption)
        .help(isFast ? "Bu hızla giderse limit, yenilenmeden önce dolar." : "")
        .accessibilityElement(children: .combine)
    }

    private var isFast: Bool {
        guard let resets = window.resetsAt, let duration = window.duration else { return false }
        return Pace.evaluate(used: window.used, limit: 100, resetsAt: resets, periodDuration: duration)?.status == .behind
    }

    private var color: Color { window.remaining <= 10 ? .red : isFast ? .orange : .green }
}

struct ProvidersView: View {
    @Environment(AppModel.self) private var model
    let providers: [ProviderAccount]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Diğer sağlayıcılar").foregroundStyle(.secondary)
                Spacer()
                Button(OpenUsage.isInstalled ? "Ekle…" : "OpenUsage'ı indir…") { model.openOpenUsage() }.buttonStyle(.link)
                    .help("Codex, Cursor, Copilot, OpenCode, OpenRouter ve diğerleri OpenUsage'dan eklenir.")
            }
            if providers.isEmpty { Text("Henüz yok").foregroundStyle(.tertiary) }
            ForEach(providers) { provider in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(provider.name).lineLimit(1).truncationMode(.middle)
                        if let plan = provider.plan { Text(plan).foregroundStyle(.secondary) }
                        Spacer()
                        if provider.isStale, let fetched = provider.fetchedAt {
                            Text("\(Format.ago(fetched)) okundu").foregroundStyle(.orange)
                        }
                    }
                    ForEach(provider.resources) { row($0) }
                }
            }
        }
        .font(.caption)
    }

    @ViewBuilder private func row(_ resource: ProviderAccount.Resource) -> some View {
        let title = Format.resource(resource.id)
        switch resource.value {
        case .window(let window): WindowRow(title: title, window: window)
        case .amount(let left, let total, let unit):
            line(title, Format.amount(left, unit) + (total.map { " / " + Format.amount($0, unit) } ?? "") + " kaldı")
        case .spent(let amount, let unit): line(title, Format.amount(amount, unit) + " harcandı")
        }
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack { Text(title).foregroundStyle(.secondary); Spacer(); Text(value).monospacedDigit() }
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
                        Text(subtitle(profile)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button("Aç") { model.open(profile) }
                        .controlSize(.small).disabled(profile.isRunning || !ManagerCommand.isInstalled)
                        .help(profile.isRunning ? "Zaten açık" : "claude-manager open \(profile.id)")
                }
            }
        }
    }

    private func subtitle(_ profile: Profile) -> String {
        profile.currentAccount.map(model.name) ?? "Giriş yapılmamış"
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
