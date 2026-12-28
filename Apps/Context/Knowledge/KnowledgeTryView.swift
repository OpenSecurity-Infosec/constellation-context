import ContextIndex
import SwiftUI

/// "Try it": a question for every source that would be asked, and under it
/// which of them answered and how fast.
struct KnowledgeTryView: View {
    @Bindable var vaults: LinkedVaultsModel
    var isTyping: FocusState<Bool>.Binding
    @Environment(\.settingsScroll) private var scroll

    private static let answersID = "knowledge.try.answers"
    /// The rows are there, and then each has answered or is late. What comes
    /// after that doesn't move the page under the person's hand.
    private var progress: Int { vaults.tried.isEmpty ? 0 : vaults.tried.contains { $0.outcome == .waiting } ? 1 : 2 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsBlockLabel(text: "Try it")
            HStack(spacing: 8) {
                TextField("What would you look for?", text: $vaults.question)
                    .textFieldStyle(.plain).font(.system(size: 15)).foregroundStyle(Color.ctx(.text))
                    .focused(isTyping)
                    .onSubmit { vaults.tryIt() }
                    .accessibilityIdentifier("settings.knowledge.try").accessibilityLabel("A question to try")
                if vaults.question.contains(where: { !$0.isWhitespace }) {
                    Button { vaults.tryIt() } label: { Text("Ask").ctxLine(14, .accent).frame(height: 28).contentShape(Rectangle()) }
                        .buttonStyle(.plain).ctxFocusRing(radius: 4)
                        .accessibilityIdentifier("settings.knowledge.try.ask")
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.ctx(isTyping.wrappedValue ? .accent : .faint), lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture { isTyping.wrappedValue = true }
            .padding(.top, 7)
            if vaults.tried.isEmpty {
                Text(KnowledgeWords.plan(ask: vaults.wouldAsk, skip: vaults.wouldSkip)).ctxLine(14, .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
                    .accessibilityIdentifier("settings.knowledge.try.plan")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(vaults.tried) { line($0) }
                    if !vaults.wouldSkip.isEmpty {
                        Text(KnowledgeWords.skipped(vaults.wouldSkip)).ctxLine(14, .secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 12)
                .id(Self.answersID)
            }
        }
        // The last line may be the one that says who didn't answer.
        .onChange(of: progress) { _, now in if now > 0 { scroll?(Self.answersID) } }
    }

    private func line(_ tried: LinkedVaultsModel.Tried) -> some View {
        let words = KnowledgeWords.result(tried.outcome)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(tried.card.name).ctxLine(14).lineLimit(1).layoutPriority(1)
                if let first = words.first { Text(first).ctxLine(13, .secondary).lineLimit(1).help("The first it found") }
                Spacer(minLength: 0)
                Text(words.result).ctxLine(14, words.isTrouble ? .warn : .secondary).lineLimit(1).fixedSize()
            }
            if let trouble = words.trouble { Text(trouble).ctxLine(13, .secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.knowledge.try.\(tried.id)")
    }
}
