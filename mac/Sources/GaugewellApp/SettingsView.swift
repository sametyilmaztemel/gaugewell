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
    @State private var host = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AccountSettings()
            section("Panel") {
                Toggle("Most used first", isOn: $sortsByUsage)
                Toggle("Chart of daily use", isOn: $showsChart)
                Toggle("Other providers", isOn: $showsProviders)
                Toggle("Profiles", isOn: $showsProfiles)
            }
            section("Server") {
                HStack {
                    TextField("SSH host, for example my-server", text: $host).textFieldStyle(.roundedBorder).onSubmit { if model.setServer(host) { host = model.serverHost } }
                    Button("Save") { if model.setServer(host) { host = model.serverHost } }.disabled(host == model.serverHost)
                }
                Text("Shows the worker accounts and the API use of that host. Leave it empty to hide them.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            section("General") {
                Picker("In the menu bar", selection: $menuBarPeriod) {
                    ForEach([Period.today, .week, .month]) { Text("Tokens, \($0.title.lowercased(with: Format.locale))").tag($0.rawValue) }
                    Text("Lowest remaining limit").tag("limit")
                    Text("Icon only").tag("none")
                }
                Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: setLogin))
                HStack {
                    Button("Sync SSH Settings") { model.syncSSH() }.disabled(!ManagerCommand.isInstalled)
                    Spacer()
                    Button("Quit Gaugewell") { NSApp.terminate(nil) }.disabled(model.desktopStage != nil)
                }
            }
        }
        .controlSize(.small)
        .onAppear { opensAtLogin = SMAppService.mainApp.status == .enabled; host = model.serverHost }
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
        } catch { model.notice = "The login setting did not change: \(error.localizedDescription)" }
        if enabled, SMAppService.mainApp.status == .requiresApproval {
            model.notice = "Allow it in System Settings › General › Login Items."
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
            AddAccountView(title: "Accounts").font(.headline)
            ForEach(rows) { row($0) }
            if isConfirming, !selected.isEmpty { confirmation(selected) } else {
                HStack {
                    Button("Remove Selected…", role: .destructive) { isConfirming = true }
                        .disabled(selected.isEmpty || model.isBusy)
                    Spacer()
                    if !rows.isEmpty {
                        Button(selected.count == rows.count ? "Clear Selection" : "Select All") {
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
                TextField(model.canSetEmail(account.id) ? "Email or name" : "Account name", text: $draft).textFieldStyle(.roundedBorder).onSubmit { save(account) }.onExitCommand { renaming = nil }
                Button("Save") { save(account) }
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
                        .buttonStyle(.borderless).help("Rename").accessibilityLabel("Rename \(account.title)")
                }
            }
        }
    }

    private func confirmation(_ accounts: [ManagedAccount]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Remove \(accounts.count) \(accounts.count == 1 ? "account" : "accounts")?").fontWeight(.medium)
            Text("This signs them out here. Your sessions in the Claude app and your token history are kept.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if accounts.contains(where: { $0.linked.contains { $0.kind != .claude } }) {
                Text("Codex, OpenCode Go, OpenRouter and DeepSeek accounts cannot be restored and must be added again. Saved API keys are deleted.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Remove", role: .destructive) {
                    let chosen = accounts
                    isConfirming = false
                    Task { selection = await model.remove(chosen) }
                }
                .disabled(model.isBusy)
                Button("Cancel") { isConfirming = false }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private var removed: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Removed").font(.caption).foregroundStyle(.secondary)
            ForEach(model.hiddenAccounts, id: \.self) { account in
                HStack {
                    Text(model.name(account)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Restore") { model.restore(account) }.buttonStyle(.link)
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
