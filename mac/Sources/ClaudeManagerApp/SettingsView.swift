import ServiceManagement
import SwiftUI
import UsageCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("menuBarPeriod") private var menuBarPeriod = "today"
    @AppStorage("sortsByUsage") private var sortsByUsage = false
    @AppStorage("showsChart") private var showsChart = true
    @AppStorage("showsProviders") private var showsProviders = true
    @AppStorage("showsProfiles") private var showsProfiles = true
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AccountSettings()
            section("Panel") {
                Toggle("Çok kullanan üstte", isOn: $sortsByUsage)
                Toggle("Son 14 gün grafiği", isOn: $showsChart)
                Toggle("Diğer sağlayıcılar", isOn: $showsProviders)
                Toggle("Profiller", isOn: $showsProfiles)
            }
            section("Genel") {
                Picker("Menü çubuğunda", selection: $menuBarPeriod) {
                    ForEach([Period.today, .week, .month]) { Text("Token, \($0.title.lowercased(with: Format.locale))").tag($0.rawValue) }
                    Text("En az kalan limit").tag("limit")
                    Text("Yalnızca simge").tag("none")
                }
                Toggle("Mac açılınca başlat", isOn: Binding(get: { opensAtLogin }, set: setLogin))
                HStack {
                    Button("SSH ayarlarını eşitle") { model.syncSSH() }.disabled(!ManagerCommand.isInstalled)
                    Spacer()
                    Button("Claude Manager'dan çık") { NSApp.terminate(nil) }.disabled(model.desktopStage != nil)
                }
            }
        }
        .controlSize(.small)
        .onAppear { opensAtLogin = SMAppService.mainApp.status == .enabled }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { model.notice = "Başlatma ayarı değişmedi: \(error.localizedDescription)" }
        if enabled, SMAppService.mainApp.status == .requiresApproval {
            model.notice = "Sistem Ayarları › Genel › Oturum Açma Öğeleri bölümünden izin ver."
            SMAppService.openSystemSettingsLoginItems()
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}

private struct AccountSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<String> = []
    @State private var isConfirming = false
    @State private var renaming: String?
    @State private var draft = ""

    var body: some View {
        let rows = model.manageableAccounts
        let selected = rows.filter { selection.contains($0.id) }
        VStack(alignment: .leading, spacing: 6) {
            AddAccountView(title: "Hesaplar").font(.headline)
            ForEach(rows) { row($0) }
            if isConfirming, !selected.isEmpty { confirmation(selected) } else {
                HStack {
                    Button("Seçilenleri kaldır…", role: .destructive) { isConfirming = true }
                        .disabled(selected.isEmpty || model.isBusy)
                    Spacer()
                    if !rows.isEmpty {
                        Button(selected.count == rows.count ? "Seçimi temizle" : "Hepsini seç") {
                            selection = selected.count == rows.count ? [] : Set(rows.map(\.id))
                        }
                        .buttonStyle(.link)
                    }
                }
            }
            if !model.hiddenAccounts.isEmpty { removed }
        }
    }

    @ViewBuilder private func row(_ account: ManagedAccount) -> some View {
        if renaming == account.id {
            HStack {
                TextField(model.canSetEmail(account.id) ? "E-posta ya da ad" : "Hesap adı", text: $draft).textFieldStyle(.roundedBorder).onSubmit { save(account) }.onExitCommand { renaming = nil }
                Button("Kaydet") { save(account) }
            }
        } else {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { selection.contains(account.id) }, set: { on in
                    if on { selection.insert(account.id) } else { selection.remove(account.id) }
                    isConfirming = false
                })) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(account.title).lineLimit(1).truncationMode(.middle)
                        Text(account.detail).font(.caption2).foregroundStyle(account.isSignedIn ? .green : .secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer()
                if account.canRename {
                    Button { draft = model.names[account.id] ?? ""; renaming = account.id } label: { Image(systemName: "pencil") }
                        .buttonStyle(.borderless).help("Ad ver").accessibilityLabel("\(account.title) hesabına ad ver")
                }
            }
        }
    }

    private func confirmation(_ accounts: [ManagedAccount]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(accounts.count) hesap kaldırılsın mı?").fontWeight(.medium)
            Text("Buradaki girişleri kapanır. Claude uygulamasındaki oturumların ve token geçmişin silinmez.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if accounts.contains(where: { $0.linked.contains { $0.kind != .claude } }) {
                Text("Codex, OpenRouter ve DeepSeek hesapları geri getirilemez, yeniden eklemen gerekir. Kayıtlı API anahtarı silinir.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Kaldır", role: .destructive) {
                    let chosen = accounts
                    isConfirming = false
                    Task { selection = await model.remove(chosen) }
                }
                .disabled(model.isBusy)
                Button("Vazgeç") { isConfirming = false }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private var removed: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Kaldırılanlar").font(.caption).foregroundStyle(.secondary)
            ForEach(model.hiddenAccounts, id: \.self) { account in
                HStack {
                    Text(model.name(account)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Geri getir") { model.restore(account) }.buttonStyle(.link)
                }
                .font(.caption)
            }
        }
        .padding(.top, 4)
    }

    private func save(_ account: ManagedAccount) {
        model.rename(account.id, to: draft)
        renaming = nil
    }
}
