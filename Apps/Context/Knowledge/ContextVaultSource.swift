import ContextIndex

/// The Context vault, asked like the vaults linked to it. ⌘K asks the index
/// itself; this is for trying a question in Settings.
struct ContextVaultSource: KnowledgeSource {
    let card = SourceCard.context
    let look: @MainActor @Sendable (_ text: String) async throws -> PersonAnswer

    init(look: @escaping @MainActor @Sendable (_ text: String) async throws -> PersonAnswer) { self.look = look }

    func find(_ text: String) async throws -> SourceAnswer {
        let answer = try await look(text)
        return SourceAnswer(hits: answer.hits, terms: answer.terms)
    }
}
