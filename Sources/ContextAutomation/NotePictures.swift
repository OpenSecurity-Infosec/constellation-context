import ContextDocuments
import ContextDomain
import Foundation

/// The pictures placed in a note, in order, each after a line that names it.
/// Only files inside the vault. Nothing is ever fetched from the web.
struct NotePictures {
    let gate: FileGate
    let maker: HandoverMaker
    let app: ClientApp
    var budget = HandoverRequest.defaultTokens

    struct Embed: Equatable {
        let target: String
        let isWeb: Bool
    }

    /// A note can hold thousands. Past this they are only counted.
    static let mostEmbeds = 100

    // MARK: - Finding them in the text

    private static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "svg"]

    /// `![[name|300]]`, `![alt](path "title")` and `![alt](<path>)`, outside
    /// code. Those that begin within `bytes`, UTF-8 offsets in the text.
    static func embeds(in text: String, bytes: Range<Int>) -> [Embed] {
        guard let pattern = try? NSRegularExpression(
            pattern: #"!\[\[([^\]\n]+)\]\]|!\[[^\]\n]*\]\(\s*(<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)\)"#) else { return [] }
        let start = text.utf8.index(text.startIndex, offsetBy: bytes.lowerBound, limitedBy: text.endIndex) ?? text.endIndex
        let end = text.utf8.index(start, offsetBy: bytes.count, limitedBy: text.endIndex) ?? text.endIndex
        var found: [Embed] = []
        var fence: String?
        text.enumerateSubstrings(in: text.startIndex..<end, options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            let trimmed = text[line].drop(while: \.isWhitespace)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                return
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
                return
            }
            guard line.upperBound > start, text[line].contains("![") else { return }
            // The line may run past the page, so an embed cut by it counts
            // for the page it begins on.
            let whole = text.lineRange(for: line)
            for match in pattern.matches(in: text, range: NSRange(whole, in: text)) {
                guard let range = Range(match.range, in: text), range.lowerBound >= start, range.lowerBound < end,
                      !isInCode(text[whole.lowerBound..<range.lowerBound]) else { continue }
                if let wiki = Range(match.range(at: 1), in: text) {
                    let name = text[wiki].prefix { $0 != "|" && $0 != "#" }.trimmingCharacters(in: .whitespaces)
                    if isPicture(name) { found.append(Embed(target: name, isWeb: false)) }
                } else if let link = Range(match.range(at: 2), in: text) {
                    let target = path(String(text[link]))
                    let isWeb = target.range(of: #"^([A-Za-z][A-Za-z0-9+.-]*:|//)"#, options: .regularExpression) != nil
                    if isWeb || isPicture(target) { found.append(Embed(target: target, isWeb: isWeb)) }
                }
            }
        }
        return found
    }

    /// An odd number of backticks before it on the line.
    private static func isInCode(_ before: Substring) -> Bool { !before.count { $0 == "`" }.isMultiple(of: 2) }

    private static func isPicture(_ name: String) -> Bool { extensions.contains((name as NSString).pathExtension.lowercased()) }

    /// The path in `(path "title")`, with `%20` made a space.
    private static func path(_ link: String) -> String {
        var link = link.trimmingCharacters(in: .whitespaces)
        if link.hasPrefix("<") { link = String(link.dropFirst().prefix { $0 != ">" }) } else if
            let title = link.range(of: #"\s+("[^"]*"|'[^']*')$"#, options: .regularExpression) {
            link = String(link[..<title.lowerBound])
        }
        return link.removingPercentEncoding ?? link
    }

    // MARK: - Finding the files

    /// Next to the note, then from the top of the vault, then by name
    /// anywhere in it, as Obsidian does.
    private func path(of target: String, notePath: String, names: inout [String: String]?) -> String? {
        let folder = notePath.split(separator: "/").dropLast().map(String.init)
        for start in [folder, []] {
            if let path = Self.join(start, target), gate.locate(path) != nil { return path }
        }
        guard !target.contains("/") else { return nil }
        if names == nil { names = allNames() }
        return names?[Self.key(target)]
    }

    /// Nil when `..` climbs out of the vault.
    private static func join(_ folder: [String], _ target: String) -> String? {
        guard !target.hasPrefix("/") else { return nil }
        var parts = folder
        for part in target.split(separator: "/") where part != "." {
            if part != ".." { parts.append(String(part)) } else if parts.popLast() == nil { return nil }
        }
        return parts.joined(separator: "/")
    }

    private static func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    /// Every picture an AI may know of, by name. With two of a name, the
    /// shortest path wins, so a hidden one must not take the place.
    private func allNames() -> [String: String] {
        let root = gate.vault.root.resolvingSymlinksInPath()
        guard let hidden = try? gate.vault.hiddenFromAIs(), let walker = FileManager.default.enumerator(
            atPath: root.path) else { return [:] }
        var found: [String: String] = [:]
        var seen = 0
        while let path = walker.nextObject() as? String {
            seen += 1
            guard seen <= 100_000, !Task.isCancelled else { break }
            let name = (path as NSString).lastPathComponent
            if name.hasPrefix(".") || path.lowercased() == "clipboard" {
                walker.skipDescendants()
                continue
            }
            let type = hidden.hasFolders ? walker.fileAttributes?[.type] as? FileAttributeType : nil
            if type == .typeDirectory, hidden.hides(at: root.appendingPathComponent(path)) {
                walker.skipDescendants()
                continue
            }
            guard Self.isPicture(name), type != .typeSymbolicLink || gate.locate(path) != nil else { continue }
            let key = Self.key(name)
            if let old = found[key], (old.count, old) <= (path.count, path) { continue }
            found[key] = path
        }
        return found
    }

    // MARK: - Handing them over

    func blocks(for embeds: [Embed], notePath: String) async throws -> [ToolReply.ContentBlock] {
        guard !embeds.isEmpty else { return [.text("This page of the note has no pictures.")] }
        guard app.takesPictures else {
            return [.text("This app takes text only, so the pictures in this page (\(embeds.count)) were not sent.")]
        }
        var blocks: [ToolReply.ContentBlock] = []
        var names: [String: String]?
        var tokens = budget, base64 = maker.limits.answerBase64, sent = 0
        var isFull = false, unchecked = false
        let deadline = ContinuousClock.now + .seconds(maker.limits.seconds)
        for (index, embed) in embeds.prefix(Self.mostEmbeds).enumerated() {
            try Task.checkCancellation()
            let shown = truncatedForMessage(flattened(embed.target), limit: 200)
            let title = "Picture \(index + 1) of \(embeds.count), \(shown)"
            guard !embed.isWeb else {
                blocks.append(.text("\(title): it is on the web, and Context doesn't fetch it."))
                continue
            }
            // Private, missing and outside the vault all end here.
            let gone = ToolReply.ContentBlock.text("\(title): not available.")
            guard let path = path(of: embed.target, notePath: notePath, names: &names) else {
                blocks.append(gone)
                continue
            }
            if ContinuousClock.now >= deadline { isFull = true }
            do {
                let allowed = try gate.open(path)
                guard allowed.file.kind == .image else {
                    blocks.append(gone)
                    continue
                }
                let later = ToolReply.ContentBlock.text(
                    "\(title): not sent, because this answer is full. To see it, call read_file with path \(flattened(allowed.path)).")
                guard !isFull, sent < maker.limits.pictures else {
                    blocks.append(later)
                    continue
                }
                do {
                    let (picture, isChecked) = try await maker.picture(
                        of: allowed.file, label: "\(title):", marks: allowed.marks, size: app.size,
                        budget: tokens, maxBase64: maker.limits.pictureBase64, mayShrink: false)
                    try gate.confirm(allowed)
                    guard let picture, picture.base64Count <= base64 else {
                        // Later ones wait too, so the order stays clear.
                        isFull = true
                        blocks.append(later)
                        continue
                    }
                    tokens -= picture.tokens
                    base64 -= picture.base64Count
                    sent += 1
                    if !isChecked { unchecked = true }
                    blocks += [.text(picture.label), .image(data: picture.data, mimeType: picture.mimeType)]
                } catch let error as HandoverError {
                    try gate.confirm(allowed)
                    blocks.append(.text("\(title): not sent. \(error.message)"))
                }
            } catch FileGate.Refusal.failed(let error) {
                blocks.append(.text("\(title): not sent. \(error.message)"))
            } catch is FileGate.Refusal {
                blocks.append(gone)
            }
        }
        if unchecked { blocks.append(.text(BlackOut.uncheckedPictures)) }
        if embeds.count > Self.mostEmbeds {
            blocks.append(.text("Pictures \(Self.mostEmbeds + 1) to \(embeds.count) were not looked at. Ask for them by path with read_file."))
        }
        return blocks
    }
}
