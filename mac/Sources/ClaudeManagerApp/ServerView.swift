import SwiftUI
import UsageCore

struct ServerView: View {
    @Environment(AppModel.self) private var model
    let period: Period
    @State private var expanded: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Server · \(model.serverHost)").lineLimit(1)
                Spacer()
                if let status = model.server {
                    Text(status.paused ? "Paused" : "\(status.workers) of \(status.workerLimit) workers")
                        .foregroundStyle(status.paused ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                }
            }
            .foregroundStyle(.secondary)
            if let status = model.server {
                ForEach(status.accounts.filter { !$0.paysPerUse }) { row($0, readAt: status.readAt) }
                if period == .all { Text("Each worker's figure covers 30 days. The total above keeps older days too.").fixedSize(horizontal: false, vertical: true).foregroundStyle(.tertiary) }
                if !status.countsTowardTotal {
                    Text("Not in the total yet: install the newer ekip-ozet on the server.").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            } else if model.serverProblem == nil {
                HStack { ProgressView().controlSize(.mini); Text("Reading the server…") }
            }
            if let problem = model.serverProblem {
                Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
    }

    private func row(_ account: ServerStatus.Account, readAt: Date) -> some View {
        let tokens = account.tokens(period)
        return VStack(alignment: .leading, spacing: 2) {
            Button { expanded = expanded == account.slot ? nil : account.slot } label: {
                HStack(spacing: 6) {
                    Circle().fill(account.running > 0 ? Color.green : Color.secondary.opacity(0.3)).frame(width: 6, height: 6)
                    Text(account.isLead ? "Lead" : "Worker \(account.slot)")
                    Text(account.email.isEmpty ? "Not signed in" : model.name(account.email)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Format.tokens(tokens.total)).monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).rotationEffect(.degrees(expanded == account.slot ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Group {
                if account.needsLogin { Text("Sign-in needed on the server").foregroundStyle(.orange) }
                else if let days = account.daysOfLogin() { Text(days == 0 ? "The sign-in ends today" : "The sign-in ends in \(days) \(days == 1 ? "day" : "days")").foregroundStyle(.orange) }
                if account.limitsRead { ReadingView(reading: account.limits(readAt: readAt)) }
                else if !account.needsLogin { Text("Limits could not be read").foregroundStyle(.secondary) }
                if expanded == account.slot { details(account) }
            }
            .padding(.leading, 12)
        }
    }

    private func details(_ account: ServerStatus.Account) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let roles = account.roles(period)
            if roles.contains(where: { $0.name != "other" }) {
                ForEach(roles, id: \.name) { line($0.name.capitalized, $0.tokens) }
                Divider()
            }
            ForEach(account.models(period), id: \.name) { line(Format.model($0.name), $0.tokens) }
            if account.tokens(period).messages == 0 { Text("No use in this period") }
        }
        .foregroundStyle(.secondary)
    }

    private func line(_ title: String, _ tokens: Tokens) -> some View {
        HStack { Text(title); Spacer(); Text(Format.tokens(tokens.total)).monospacedDigit() }
    }
}
