import ContextIndex
import SwiftUI

/// "Try it": a question for every source that would be asked, and under it
/// which of them answered and how fast.
struct KnowledgeTryView: View {
    @Bindable var vaults: LinkedVaultsModel
    var isTyping: FocusState<Bool>.Binding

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
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(vaults.tried) { line($0) }
                    if !vaults.wouldSkip.isEmpty {
                        Text(KnowledgeWords.skipped(vaults.wouldSkip)).ctxLine(14, .secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 12)
            }
        }
    }

    private func line(_ tried: LinkedVaultsModel.Tried) -> some View {
        let words = KnowledgeWords.result(tried.outcome)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(tried.card.name).ctxLine(14).lineLimit(1)
                Spacer(minLength: 0)
                Text(words.result).ctxLine(14, words.isTrouble ? .warn : .secondary).lineLimit(1).fixedSize()
            }
            if let more = words.more { Text(more).ctxLine(13, .secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.knowledge.try.\(tried.id)")
    }
}
