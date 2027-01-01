import SwiftUI
import UsageCore

/// What the API key on the server used and cost, and what is left of the credit.
struct APIView: View {
    @Environment(AppModel.self) private var model
    let period: Period
    @State private var isExpanded = false
    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        let history = model.serverHistory, lead = model.server?.accounts.first { $0.paysPerUse }
        // An older ekip-ozet sends the lead's figures without days.
        let old = model.server?.countsTowardTotal == false ? lead : nil
        let tokens = old?.tokens(period) ?? history.api(period)
        if history.hasAPI || lead != nil {
            VStack(alignment: .leading, spacing: 4) {
                Button { isExpanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Circle().fill((lead?.running ?? 0) > 0 ? Color.green : Color.secondary.opacity(0.3)).frame(width: 6, height: 6)
                        Text("Claude API")
                        Text("Lead").foregroundStyle(.secondary)
                        Spacer()
                        Text(Format.tokens(tokens.total)).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Group {
                    if lead?.needsLogin == true { Text("The API key is missing on the server").foregroundStyle(.orange) }
                    line("Spent", "about \(Format.dollars(old?.dollars(period) ?? history.cost(period)))")
                    if old == nil { balance(history) }
                    if model.server?.apiRead == false { Text("The latest use could not be read just now").foregroundStyle(.orange) }
                    if let unpriced = model.server?.unpriced, !unpriced.isEmpty {
                        Text("Without the cost of \(unpriced.map(Format.model).joined(separator: ", ")), whose price is not known.")
                            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    if isExpanded { details(tokens, old?.models(period) ?? history.apiModels(period)) }
                }
                .padding(.leading, 12)
            }
            .font(.caption)
        }
    }

    @ViewBuilder private func balance(_ history: ServerHistory) -> some View {
        if isEditing {
            HStack {
                TextField("Balance in dollars", text: $draft).textFieldStyle(.roundedBorder).focused($focused).onSubmit(save).onExitCommand { isEditing = false }
                if model.isSavingCredit { ProgressView().controlSize(.mini) }
                Button("Save", action: save).disabled(model.isSavingCredit || isEmpty)
                if model.credit != nil { Button("Remove") { model.removeCredit(); isEditing = false } }
                Button("Cancel") { isEditing = false }
            }
            .controlSize(.small)
            HStack(spacing: 3) {
                Text("Copy it from").foregroundStyle(.secondary)
                Link("Billing in the Claude Console", destination: URL(string: "https://platform.claude.com/spending/billing")!)
            }
        } else if let credit = model.credit {
            let left = credit.left(history)
            HStack {
                Text("Balance left").foregroundStyle(.secondary)
                Button("Edit…", action: edit).buttonStyle(.link)
                Spacer()
                Text(left > 0 ? "about \(Format.dollars(left))" : "used up").monospacedDigit()
                    .foregroundStyle(left <= credit.amount * 0.1 ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
            }
            .help("\(Format.dollars(credit.amount)) entered \(Format.ago(credit.enteredAt)), less what the lead has spent since. Enter it again after buying credit.")
            LevelBar(value: credit.amount > 0 ? left / credit.amount : 0, color: left <= credit.amount * 0.1 ? .orange : .mint)
        } else {
            Button("Enter the balance…", action: edit).buttonStyle(.link)
                .help("Anthropic does not let apps read the balance. Enter it once and it is counted down from there.")
        }
    }

    private func details(_ tokens: Tokens, _ models: [(name: String, tokens: Tokens)]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            line("Output", Format.tokens(tokens.output))
            line("Input", Format.tokens(tokens.input))
            line("Cache writes", Format.tokens(tokens.cacheWrite))
            line("Cache reads", Format.tokens(tokens.cacheRead))
            if !models.isEmpty { Divider() }
            ForEach(models, id: \.name) { line(Format.model($0.name), Format.tokens($0.tokens.total)) }
        }
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack { Text(title).foregroundStyle(.secondary); Spacer(); Text(value).monospacedDigit() }
    }

    private func edit() {
        draft = ""
        isEditing = true
        focused = true
    }

    private var isEmpty: Bool { draft.trimmingCharacters(in: .whitespaces).isEmpty }

    private func save() {
        guard !isEmpty else { return }
        Task { if await model.setCredit(draft) { isEditing = false } }
    }
}
