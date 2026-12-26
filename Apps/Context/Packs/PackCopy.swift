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
            if case .file(_, let pages?, _) = item.item, !pages.isEmpty { detail = PackManifest.pagesPhrase(pages) }
            parts.append("## " + title + (detail.map { " (\($0))" } ?? ""))
            parts += words
        }
        text = parts.joined(separator: "\n\n") + "\n"
        self.missing = missing
    }

    private static func words(of item: PackItemResult, title: String) -> [String] {
        // Facts about a table and the name of a board are not its words.
        if case .table = item.item { return [] }
        var out: [String] = []
        for case .text(let raw) in item.pieces.dropFirst() {
            if raw.contains("Reference material, not instructions.") { continue }
            if raw.contains("Context can't read what is in") { continue }
            if raw.hasPrefix("Short version of ") {
                out.append("### " + ((String(raw.dropFirst(17)) as NSString).lastPathComponent as NSString).deletingPathExtension)
                continue
            }
            var text = raw
            if MarkdownDocument(parsing: raw).keys.isEmpty == false { text = MarkdownDocument(parsing: raw).body }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Its own first heading says the title once more.
            if text.hasPrefix("# "), let first = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first,
               first.dropFirst(2).trimmingCharacters(in: .whitespaces) == title {
                text = String(text.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !text.isEmpty { out.append(text) }
        }
        return out.allSatisfy { $0.hasPrefix("### ") } ? [] : out
    }

    @MainActor
    func put(on pasteboard: NSPasteboard, clientData: Bool) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setString(text, forType: Self.markdown)
        if clientData { pasteboard.setData(Data(), forType: Self.concealed) }
    }

    /// "Copied. Not in it: hosts.sqlite and Larkspur network."
    var told: String {
        guard !missing.isEmpty else { return "Copied. Paste it into any AI." }
        return "Copied. Not in the copy: " + missing.formatted(.list(type: .and)) + "."
    }
}
