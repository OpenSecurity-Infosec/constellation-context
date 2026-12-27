import ContextDomain
import Foundation

/// Where a passage says that it is from: what its links lead to.
public enum PassageSource: Hashable, Sendable {
    /// Another note or a file, by the name the link uses, and the part of it.
    case note(name: String, part: String?)
    /// A web page, by its host.
    case web(host: String)
    /// A footnote's own words, when they have no link.
    case words(String)
}

/// Reads the links of a page. No disk, and nothing is guessed: a passage
/// without a link has no source here.
public struct PageSources: Sendable {
    private let notes: [String: String]
    /// From the note's properties: `source`, `sources`, `from`, `url`.
    public let ofPage: [PassageSource]

    public init(page text: String) {
        var notes: [String: String] = [:]
        if text.contains("]:"), let footnote = Self.footnote {
            let ns = text as NSString
            for match in footnote.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                notes[ns.substring(with: match.range(at: 1))] = ns.substring(with: match.range(at: 2))
            }
        }
        self.notes = notes
        var ofPage: [PassageSource] = []
        if let range = CanvasTypography.propertiesRange(in: text as NSString) {
            var isSource = false
            (text as NSString).substring(with: range).enumerateLines { line, _ in
                if let colon = line.firstIndex(of: ":"), line.first?.isWhitespace == false, line.first != "-" {
                    isSource = ["source", "sources", "from", "url"].contains(line[..<colon].lowercased())
                    if isSource { ofPage += Self.value(String(line[line.index(after: colon)...])) }
                } else if isSource {
                    ofPage += Self.value(line.trimmingCharacters(in: CharacterSet(charactersIn: " \t-")))
                }
            }
        }
        self.ofPage = ofPage
    }

    /// In the order they stand there, each once.
    public func sources(of passage: String) -> [PassageSource] {
        var found: [(place: Int, source: PassageSource)] = Self.links(in: passage)
        let ns = passage as NSString
        for match in Self.reference?.matches(in: passage, range: NSRange(location: 0, length: ns.length)) ?? [] {
            guard let words = notes[ns.substring(with: match.range(at: 1))] else { continue }
            let links = Self.links(in: words).map(\.source)
            found += (links.isEmpty ? [.words(words.trimmingCharacters(in: .whitespaces))] : links).map { (match.range.location, $0) }
        }
        var seen: Set<PassageSource> = []
        return found.sorted { $0.place < $1.place }.map(\.source).filter { seen.insert($0).inserted }
    }

    /// A property's value: a link, an address, or a file's name.
    private static func value(_ text: String) -> [PassageSource] {
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
        guard !bare.isEmpty, bare != "[]" else { return [] }
        let links = links(in: bare).map(\.source)
        return links.isEmpty ? [.words(bare)] : links
    }

    private static func links(in text: String) -> [(place: Int, source: PassageSource)] {
        let ns = text as NSString, whole = NSRange(location: 0, length: ns.length)
        var out: [(Int, PassageSource)] = []
        if text.contains("[[") {
            for match in wiki?.matches(in: text, range: whole) ?? [] {
                let target = ns.substring(with: match.range(at: 1)).split(separator: "#", maxSplits: 1).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \\")) }
                guard let first = target.first, !first.isEmpty else { continue }
                var name = (first as NSString).lastPathComponent
                if name.lowercased().hasSuffix(".md") { name = String(name.dropLast(3)) }
                let part = target.count > 1 ? target[1].replacingOccurrences(of: "page=", with: "page ") : nil
                out.append((match.range.location, .note(name: name, part: part.flatMap { $0.isEmpty ? nil : $0 })))
            }
        }
        if text.contains("://") {
            for match in web?.matches(in: text, range: whole) ?? [] {
                guard let host = URL(string: ns.substring(with: match.range))?.host() else { continue }
                out.append((match.range.location, .web(host: host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)))
            }
        }
        return out
    }

    private static let wiki = try? NSRegularExpression(pattern: "\\[\\[([^\\[\\]|\\n]+)(?:\\|[^\\[\\]\\n]*)?\\]\\]")
    private static let web = try? NSRegularExpression(pattern: "https?://[^\\s<>)\\]\"|]+", options: .caseInsensitive)
    private static let footnote = try? NSRegularExpression(pattern: "^\\[\\^([^\\]\\s]+)\\]:[ \\t]*(.+)$", options: .anchorsMatchLines)
    private static let reference = try? NSRegularExpression(pattern: "\\[\\^([^\\]\\s]+)\\](?!:)")
}
