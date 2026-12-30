import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Synchronization

/// Watches what an AI reads and writes one line per hop to the lookup log.
///
/// Context works out where the reader came from itself, from the call and the
/// last results it gave this reader. It never asks the model. One observer
/// serves one connection, so the run and step numbers are that reader's.
public final class ToolObserver: Sendable {
    private struct Seen {
        var path: String
        var tags: Set<String>
        var links: [String]
    }

    private struct State {
        var step = 0
        var search: (query: String, paths: Set<String>)?
        var lastRead: Seen?
    }

    private let state = Mutex(State())
    public let run: String

    public init(run: String? = nil) {
        self.run = run ?? "r-" + String(UUID().uuidString.lowercased().prefix(4))
    }

    /// The tools whose answers are lookups.
    static let reading: Set<String> = ["read_note", "read_file", "read_pack", "look"]
    static let searching = "search_context"

    /// Called after a tool has answered. Never throws and never changes the
    /// answer; a log that cannot be written is only missed.
    func observe(tool: String, arguments: [String: JSONValue], structured: JSONValue?, context: ToolContext) async {
        guard tool == Self.searching || Self.reading.contains(tool) else { return }
        let vault = context.workspace.vault
        let reader = Self.readerName(context)
        let now = context.now()
        let run = run
        await Task.detached(priority: .utility) { [self] in
            guard var paths = LookupPath(vault: vault) else { return }
            if tool == Self.searching {
                let query = arguments["query"]?.stringValue ?? ""
                let found = (structured?.objectValue?["results"]?.arrayValue ?? [])
                    .compactMap { $0.objectValue?["path"]?.stringValue }
                let shown = paths.visible(Array(found.prefix(LookupRecord.maxPaths)))
                guard !shown.isEmpty else { return }
                let step = state.withLock { state -> Int in
                    state.step += 1
                    state.search = (query, Set(shown))
                    return state.step
                }
                let record = LookupRecord(at: now, reader: reader, run: run, step: step, from: [],
                                          via: LookupVia(kind: .search, value: BlackOut.cover(query).text),
                                          to: shown, action: "search")
                LookupLog(vault: vault).append(record, now: now)
                return
            }
            let named = structured?.objectValue?["path"]?.stringValue ?? arguments["path"]?.stringValue ?? ""
            guard let path = LookupPath.clean(named), paths.isVisible(path) else { return }
            let seen = Self.seen(path, vault: vault)
            let (step, from, via) = state.withLock { state -> (Int, [String], LookupVia?) in
                state.step += 1
                let way = Self.way(to: seen, previous: state.lastRead, search: state.search)
                state.lastRead = seen
                return (state.step, way.from, way.via)
            }
            // The place it came from may have become private since.
            let record = LookupRecord(at: now, reader: reader, run: run, step: step, from: paths.visible(from),
                                      via: via, to: [path], action: "read")
            LookupLog(vault: vault).append(record, now: now)
        }.value
    }

    /// Who is reading: what the AI calls itself, else the app, else nobody.
    static func readerName(_ context: ToolContext) -> String {
        if let agent = context.agent, !agent.isEmpty { return agent }
        let title = context.app.title
        return title == ClientApp.unknown.title ? "unknown" : title.lowercased()
    }

    // MARK: - Where a hop came from

    private static func seen(_ path: String, vault: BaseVault) -> Seen {
        let file = vault.url(forRelativePath: path)
        guard ["md", "markdown", "txt"].contains(file.pathExtension.lowercased()),
              let data = try? Data(contentsOf: file), data.count <= 2 * 1_048_576 else {
            return Seen(path: path, tags: [], links: [])
        }
        let text = String(decoding: data, as: UTF8.self)
        let tags = Set(MarkdownDocument(parsing: text).tags.map { $0.lowercased() })
        return Seen(path: path, tags: tags, links: wikilinkTargets(text))
    }

    /// `[[Target]]`, `[[Target|alias]]`, `[[Target#heading]]` and `![[Target]]`.
    static func wikilinkTargets(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\[\[([^\]\n]{1,200})\]\]"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).prefix(500).compactMap { match in
            var target = ns.substring(with: match.range(at: 1))
            if let bar = target.firstIndex(of: "|") { target = String(target[..<bar]) }
            if let hash = target.firstIndex(of: "#") { target = String(target[..<hash]) }
            target = target.trimmingCharacters(in: .whitespaces).lowercased()
            return target.isEmpty ? nil : target
        }
    }

    private static func isLinked(_ path: String, from links: [String]) -> Bool {
        let lower = path.lowercased()
        let bare = (lower as NSString).deletingPathExtension
        return links.contains { link in
            lower == link || lower.hasSuffix("/" + link) || bare == link || bare.hasSuffix("/" + link)
        }
    }

    private static func way(to now: Seen, previous: Seen?, search: (query: String, paths: Set<String>)?)
        -> (from: [String], via: LookupVia?) {
        if let search, search.paths.contains(now.path) {
            return ([], LookupVia(kind: .search, value: BlackOut.cover(search.query).text))
        }
        guard let previous, previous.path != now.path else { return ([], nil) }
        if isLinked(now.path, from: previous.links) {
            let name = ((now.path as NSString).lastPathComponent as NSString).deletingPathExtension
            return ([previous.path], LookupVia(kind: .link, value: name))
        }
        if let tag = previous.tags.intersection(now.tags).sorted().first {
            return ([previous.path], LookupVia(kind: .tag, value: tag))
        }
        let folder = (now.path as NSString).deletingLastPathComponent
        if !folder.isEmpty, folder == (previous.path as NSString).deletingLastPathComponent {
            return ([previous.path], LookupVia(kind: .folder, value: (folder as NSString).lastPathComponent))
        }
        return ([], nil)
    }
}
