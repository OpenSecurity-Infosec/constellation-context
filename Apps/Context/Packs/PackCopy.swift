import AppKit
import ContextAutomation
import ContextDocuments
import ContextDomain
import ContextVault
import Foundation

/// A pack as text to paste into any AI: a heading for each thing and its words
/// under it, in plain Markdown. No pictures, and none of the lines the engine
/// writes for an AI that asked for the pack itself.
struct PackCopy: Equatable, Sendable {
    var text: String
    /// What is in the pack and not in the copy, by the name on the screen.
    var missing: [String]
    /// What only the start of is in the copy.
    var cut: [String] = []
    /// An AI that opens the pack gets pictures, and this copy has only their words.
    var hasLeftPictures = false

    static let markdown = NSPasteboard.PasteboardType("net.daringfireball.markdown")
    /// Clipboard history leaves a copy of Client data alone.
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    init(_ pack: PackResult, name: String, in vault: BaseVault) {
        var parts = ["# \(name)"], missing: [String] = []
        for item in pack.items {
            let title = PackReader.title(item.item, in: vault)
            let words = item.isIncluded ? Self.words(of: item, title: title) : []
            guard !words.isEmpty else { missing.append(title); continue }
            var detail: String?
            if case .file(let path, let pages, let wordsOnly) = item.item {
                if let pages, !pages.isEmpty { detail = PackManifest.pagesPhrase(pages) }
                if !wordsOnly, PackReader.isPicture(path) || PackReader.ending(path) == "pdf" { hasLeftPictures = true }
            }
            if item.isCut { cut.append(title) }
            parts.append("## " + title + (detail.map { " (\($0))" } ?? ""))
            parts += words
        }
        text = parts.joined(separator: "\n\n") + "\n"
        self.missing = missing
    }

    /// Without the engine's own lines. Those are known by where they stand and
    /// how they begin, so that a person's words that look like one stay in.
    private static func words(of item: PackItemResult, title: String) -> [String] {
        let texts = item.pieces.compactMap { if case .text(let text) = $0 { text } else { nil } }
        switch item.item {
        // Facts about a table are not its words.
        case .table, .unknown: return []
        // First the line that names the item, then the one that names the file.
        case .note: return clean(Array(texts.dropFirst(2)), title: title, isNote: true)
        case .file(let path, _, _), .board(let path, _):
            return clean(Array(texts.dropFirst(2)), title: title, isNote: path.lowercased().hasSuffix(".md") && !path.lowercased().hasSuffix(".excalidraw.md"))
        case .tag:
            // A label, the line that names the file, and its words, for each.
            var out: [String] = [], label: String?, bodies: [String] = []
            func close() {
                guard let path = label else { return }
                let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                let words = clean(bodies, title: name, isNote: path.lowercased().hasSuffix(".md"))
                if !words.isEmpty { out += ["### " + name] + words }
            }
            var index = 1
            while index < texts.count {
                let text = texts[index]
                if text.hasPrefix(short), index + 1 < texts.count, texts[index + 1].hasPrefix(text.dropFirst(short.count) + ". Reference material") {
                    close()
                    (label, bodies) = (String(text.dropFirst(short.count)), [])
                    index += 1
                } else { bodies.append(text) }
                index += 1
            }
            close()
            return out
        }
    }

    private static let short = "Short version of "

    private static func clean(_ bodies: [String], title: String, isNote: Bool) -> [String] {
        var out: [String] = []
        for (index, raw) in bodies.enumerated() {
            var text = raw
            func drop(_ pattern: String, with new: String = "") { text = text.replacingOccurrences(of: pattern, with: new, options: .regularExpression) }
            // "Not sent: pages 4-9 of 9. … To get them, ask again with …"
            if index > 0, index == bodies.count - 1, raw.hasPrefix("Not sent: "), raw.contains("To get them, ask again with") { continue }
            drop(#"\n\[Cut here: \d+ of \d+ characters\. Ask again with a larger max_tokens for the rest\.\]$"#, with: "\n…")
            drop(#"\n… \(short version\)$"#, with: "\n…")
            if bodies.count > 1 { drop(#"^Page \d+ of \d+:\n"#) }
            if !isNote {
                if raw.hasSuffix("Context can't read what is in it yet.") || raw.hasSuffix("Context can't read what is in this file yet.")
                    || raw == "Context can't read the words in this kind of file yet." { continue }
                drop(#"^(Page \d+ of \d+|The picture): there are no words to share here\.$"#)
                drop(#"^(Page \d+ of \d+|The picture), words:\n"#)
                drop(#"^\d+ passages have no known page and are not in this answer\.$"#)
            }
            if index == 0, isNote, !MarkdownDocument(parsing: text).keys.isEmpty { text = MarkdownDocument(parsing: text).body }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Its own first heading says the title once more.
            if index == 0, text.hasPrefix("# "), let first = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first,
               first.dropFirst(2).trimmingCharacters(in: .whitespaces) == title {
                text = String(text.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !text.isEmpty { out.append(text) }
        }
        return out
    }

    @MainActor
    func put(on pasteboard: NSPasteboard, clientData: Bool) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setString(text, forType: Self.markdown)
        if clientData { pasteboard.setData(Data(), forType: Self.concealed) }
    }

    /// "Copied as words, the pictures stay behind. Not in the copy: hosts.sqlite."
    var told: String {
        var lines = [hasLeftPictures ? "Copied as words, the pictures stay behind." : missing.isEmpty && cut.isEmpty ? "Copied. Paste it into any AI." : "Copied."]
        if !missing.isEmpty { lines.append("Not in the copy: " + missing.formatted(.list(type: .and)) + ".") }
        if !cut.isEmpty { lines.append("Only the first part fits of " + cut.formatted(.list(type: .and)) + ".") }
        return lines.joined(separator: " ")
    }
}
