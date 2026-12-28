import ContextAI
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Foundation

/// What the other notes know that a note is filled in from: those of its
/// project and those it links to.
struct FillInFound: Sendable {
    var passages: [FillInPassage] = []
    var found: WriterFound
    /// The notes the passages are from, by path.
    var ids: Set<String> = []
}

/// Finds them the way the writer does, with the same checks: no note that is
/// private, hidden, in part left out for AIs, marked Client data, tagged with
/// something in "Never from", or about another client. While that can't be
/// told, because the index isn't there yet, no other note is read at all.
///
/// A web page behind a link is not opened, nor a note in another vault.
enum FillInSources {
    static let mostNotes = 24, mostLinks = 12

    static func find(_ places: WriterPlaces, text: String, rules: PartsRules) async -> FillInFound {
        var found = WriterFound(page: WriterSources.page(text, places))
        guard let gate = WriterSources.Gate(places.vault), let reader = places.reader else { return FillInFound(found: found) }
        let (names, isWhole) = await WriterSources.names(of: reader, places.vault)
        guard let names else { return FillInFound(found: found) }
        (found.clients, found.sawIndex, found.isWhole) = (names, true, isWhole)

        var paths = projectNotes(of: text, places)
        let links = IndexReader.facts(path: places.path, text: text).links
        // What the person links to comes first.
        paths = await Array(WriterSources.targets(of: links, from: places.path, reader).prefix(mostLinks)) + paths
        var seen: Set<String> = [places.path]
        for path in paths where seen.insert(path).inserted && found.sources.count < mostNotes {
            guard let (source, mark) = gate.source(path, .fact) else { continue }
            if let mark { found.marks[source.id] = mark }
            found.sources.append(source)
        }
        if !isWhole {
            // Some notes were not looked through for the names of clients, so
            // only what says it is for this page's client may go.
            let known = ClientNames(names + found.page.clients), own = Set(found.page.clients.map(known.id))
            for at in found.sources.indices where own.isEmpty || Set(found.sources[at].clients.map(known.id)).isDisjoint(with: own) {
                found.sources[at].blocked = found.sources[at].blocked ?? "the vault is too large to check whose it is"
            }
        }
        let reading = PartsReading(page: found.page, sources: found.sources, clients: found.clients, aiMarks: [])
        found.reading = reading
        var out = FillInFound(found: found)
        for source in PartsPlanner.readable(reading, rules: rules) {
            out.passages += FillInPassage.read(source.text, title: source.title, path: source.id)
            out.ids.insert(source.id)
        }
        return out
    }

    /// The notes of the project the page is in, or says it is for: its live
    /// note and its documents.
    private static func projectNotes(of text: String, _ places: WriterPlaces) -> [String] {
        let parts = places.path.split(separator: "/").map(String.init), document = MarkdownDocument(parsing: text)
        var name = parts.count > 2 && parts[0] == "Projects" ? parts[1] : nil
        if name == nil, let said = document.existingKey(matching: ["project"]).flatMap({ document.value(for: $0) })?.trimmingCharacters(in: CharacterSet(charactersIn: " \"'[]")), !said.isEmpty {
            // Only a project there is: the name comes from the page's text.
            let folder = places.vault.url(forRelativePath: "Projects")
            name = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).first { $0.lowercased() == said.lowercased() }
        }
        guard let name, !name.hasPrefix(".") else { return [] }
        let project = ProjectFiles(vault: places.vault, name: name)
        let documents = project.documents().filter { ["md", "markdown", "txt"].contains($0.pathExtension.lowercased()) }
        return ([project.contextFile] + documents).compactMap { places.vault.relativePath(of: $0) }
    }

    /// Whether all of it may still go, asked right before it does, and again
    /// with the answer, when a note may have been written on since.
    static func mayStillGo(_ sources: FillInFound, page text: String, _ places: WriterPlaces, sameWords: Bool) -> Bool {
        guard !sources.ids.isEmpty else { return true }
        let now = WriterSources.page(text, places)
        return PartsPlanner.isForSameClients(now, as: sources.found.page, sources: sources.found.sources, clients: sources.found.clients)
            && WriterSources.mayStillGo(sources.ids, sources.found, in: places.vault, sameWords: sameWords)
    }
}
