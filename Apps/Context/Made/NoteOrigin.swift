import ContextDomain
import ContextStore
import ContextVault
import Foundation

/// Who made a note and what from, as its front matter says: `opened_by`,
/// `made_from` and `request`. Read only; the page never writes these.
struct NoteOrigin: Equatable {
    /// The front matter, both fences and the line break after them, in UTF-16.
    let headerLength: Int
    /// `opened_by`: the AI or app that made the note.
    let maker: String?
    /// `made_from`, without the link's brackets.
    let sources: [String]
    /// What the person had asked for.
    let request: String?

    /// Made by an AI, or from other files. Only then is the front matter kept
    /// off the page.
    var isMade: Bool { maker != nil || !sources.isEmpty }

    /// Nil for a note with none of the three, which is told from its first
    /// letters or its header alone, because this is asked on every key.
    init?(_ text: NSString) {
        guard let length = Self.headerLength(in: text) else { return nil }
        let document = MarkdownDocument(parsing: text.substring(to: length))
        func line(_ key: String, _ limit: Int) -> String? {
            guard let value = document.value(for: key), !document.holdsList(for: key) else { return nil }
            let clean = CleanText.line(value, limit: limit)
            return clean.isEmpty ? nil : clean
        }
        headerLength = length
        maker = line("opened_by", 60)
        request = line("request", 300)
        var seen = Set<String>()
        sources = Array(document.list(for: "made_from").map(Self.target).filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(50))
        if maker == nil, sources.isEmpty, request == nil { return nil }
    }

    /// How much of the text the page leaves out: 0 for an ordinary note.
    static func hiddenLength(in text: NSString) -> Int {
        guard let origin = NoteOrigin(text), origin.isMade else { return 0 }
        return origin.headerLength
    }

    private static let mostHeader = 64 * 1024

    /// Nil also while the closing fence has no line break, so there is always
    /// a line below for the caret.
    private static func headerLength(in text: NSString) -> Int? {
        guard text.length > 8, text.character(at: 0) == 0x2D, text.substring(to: 4) == "---\n" else { return nil }
        var at = 4
        while at < min(text.length, mostHeader) {
            let line = text.lineRange(for: NSRange(location: at, length: 0))
            at = NSMaxRange(line)
            guard line.length == 4 else { continue }
            let words = text.substring(with: line)
            if words == "---\n" || words == "...\n" { return at }
        }
        return nil
    }

    private static func target(_ link: String) -> String {
        var link = link.trimmingCharacters(in: .whitespaces)
        // Unquoted, YAML's own list brackets have been taken off already.
        for (open, close) in [("[[", "]]"), ("[", "]")] where link.hasPrefix(open) && link.hasSuffix(close) && link.count > 2 * open.count {
            link = String(link.dropFirst(open.count).dropLast(close.count))
            break
        }
        return link.trimmingCharacters(in: .whitespaces)
    }
}

/// One file a note was made from.
struct SourceLink: Equatable {
    /// Relative to the vault. Nil when there is no such file in it.
    var path: String?
    var name: String
    var kind: DocumentKind

    /// Finds what a link names, inside this vault only.
    static func find(_ target: String, in vault: BaseVault) -> SourceLink {
        var names = [target]
        // `[[Note|words]]` and `[[Note#part]]`; a file name may have these signs too.
        for sign in ["|", "#"] {
            if let first = names.last?.components(separatedBy: sign).first, !first.isEmpty, first != names.last { names.append(first) }
        }
        for name in names {
            for path in [name, name + ".md"] {
                if let path = safe(path, in: vault) { return SourceLink(path: path, name: shown(path), kind: kind(of: path)) }
            }
        }
        let last = names.last ?? target
        return SourceLink(path: nil, name: shown(last), kind: kind(of: last))
    }

    /// The path when it is a file of the vault that Context may show: no way
    /// out, by name or by a link on disk, and nothing hidden or in Clipboard.
    static func safe(_ raw: String, in vault: BaseVault) -> String? {
        guard let path = LookupPath.clean(raw), isOpen(path) else { return nil }
        let root = vault.root.resolvingSymlinksInPath().standardizedFileURL.path
        let file = vault.url(forRelativePath: path).resolvingSymlinksInPath().standardizedFileURL
        let folder = root.hasSuffix("/") ? root : root + "/"
        guard file.path.hasPrefix(folder), isOpen(String(file.path.dropFirst(folder.count))),
              (try? FileManager.default.attributesOfItem(atPath: file.path))?[.type] as? FileAttributeType == .typeRegular else { return nil }
        return path
    }

    private static func isOpen(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return !parts.isEmpty && parts.allSatisfy { !$0.hasPrefix(".") } && parts.first?.lowercased() != "clipboard"
    }

    /// Notes and boards go without their endings, as everywhere in Context.
    private static func shown(_ path: String) -> String {
        var name = (path as NSString).lastPathComponent
        for ending in [".excalidraw.md", ".excalidraw", ".md"] where name.lowercased().hasSuffix(ending) && name.count > ending.count {
            name = String(name.dropLast(ending.count))
            break
        }
        return CleanText.line(name, limit: 120)
    }

    /// By name alone: nothing is read to draw a small sign.
    private static func kind(of path: String) -> DocumentKind {
        let path = path.lowercased()
        if path.hasSuffix(".excalidraw.md") || path.hasSuffix(".excalidraw") { return .board }
        return switch (path as NSString).pathExtension {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif": .image
        case "pdf": .pdf
        case "docx": .word
        case "csv", "tsv", "sqlite", "db": .table
        case "txt": .text
        case "md", "": .note
        default: .other
        }
    }
}

/// What the page needs to show and open the files a note was made from.
@MainActor
struct SourceActions {
    var find: ([String]) -> [SourceLink]
    var open: (SourceLink) -> Void
}
