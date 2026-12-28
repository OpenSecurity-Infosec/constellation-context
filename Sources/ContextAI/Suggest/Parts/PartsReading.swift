import Foundation

/// Everything that was found for a page, gone through once: whom each source
/// names and how much of it an AI wrote. That takes long with many clients
/// and long pages, so make it off the main thread. None of it depends on what
/// the person takes out or on their rules, so choosing again is quick.
public struct PartsReading: Sendable {
    public let page: PartsPage
    let sources: [PartsSource]
    let aiMarks: Set<UInt64>
    let names: ClientNames
    /// Whom the page is for.
    let own: Set<String>

    public init(page: PartsPage, sources: [PartsSource], clients: [String], aiMarks: Set<UInt64>) {
        let names = PartsPlanner.names(page, sources, clients)
        func read(_ source: PartsSource) -> PartsSource {
            var source = source
            // What is refused anyway says nothing about itself.
            if source.blocked == nil {
                source.read = PartsSource.Read(
                    named: names.found(in: [source.id, source.title, source.about, source.text].joined(separator: "\n")),
                    aiShare: AIWords.share(of: source.text, writtenByAI: aiMarks), words: Passage.count(source.text))
            }
            source.rows = source.rows?.map(read)
            return source
        }
        (self.page, self.aiMarks, self.names) = (page, aiMarks, names)
        self.sources = sources.map(read)
        own = PartsPlanner.clients(of: page, names: names)
    }
}
