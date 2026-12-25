import ContextVault
import Foundation

/// Front matter, with LF only, joined key by key.
///
/// Only a new key at the start of a line ends what belongs to a key: blank
/// lines, comments, and anything else below it are part of its value. What is
/// above the first key is a part of its own.
enum HeaderMerge {
    /// The header with both fences, and the text below it. Nil without one.
    static func split(_ text: String) -> (header: [Substring]?, body: String) {
        guard text.utf8.starts(with: "---\n".utf8) else { return (nil, text) }
        var lines: [Substring] = [], start = text.startIndex
        while start < text.endIndex {
            let end = text.utf8[start...].firstIndex(of: 0x0A).map { text.utf8.index(after: $0) } ?? text.endIndex
            let line = text[start..<end]
            lines.append(line)
            start = end
            if lines.count > 1, isFence(line) { return (lines, String(text[end...])) }
        }
        return (nil, text)
    }

    private static func isFence(_ line: Substring) -> Bool { ["---\n", "---", "...\n", "..."].contains(line) }

    /// The key a line starts, as `MarkdownDocument` finds it, and without the
    /// quotes it may be in. Capitals count.
    static func key(of line: Substring) -> String? {
        guard let first = line.first, !first.isWhitespace, first != "#", first != "-" else { return nil }
        if first == "\"" || first == "'" {
            var name = "", rest = line.dropFirst()
            while let letter = rest.popFirst() {
                if letter == first {
                    guard rest.drop(while: \.isWhitespace).first == ":" else { break }
                    return name
                }
                if letter == "\\", first == "\"", let next = rest.first, next == "\\" || next == "\"" { name.append(rest.removeFirst()) } else { name.append(letter) }
            }
        }
        return line.firstIndex(of: ":").map { line[..<$0].trimmingCharacters(in: .whitespaces) }
    }

    /// A header's parts in order, and each key's value: every part with that
    /// key, since a broken header may have it twice.
    private struct Parts {
        var top = ""
        var all: [(key: String, text: String)] = []
        var values: [String: [String]] = [:]

        init(_ header: [Substring]?) {
            for line in header?.dropFirst().dropLast() ?? [] {
                if let key = HeaderMerge.key(of: line) { all.append((key, String(line))) }
                else if all.isEmpty { top += line }
                else { all[all.count - 1].text += line }
            }
            for part in all { values[part.key, default: []].append(part.text) }
        }
    }

    /// `lost` has the lines the file gained in a value that gave way.
    static func join(base: [Substring]?, mine: [Substring]?, theirs: [Substring]?) -> (text: String, lost: [String]) {
        let b = base?.joined() ?? "", m = mine?.joined() ?? "", t = theirs?.joined() ?? ""
        func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }
        if same(m, b) || same(m, t) { return (t, []) }
        if same(t, b) { return (m, []) }

        let old = Parts(base), my = Parts(mine), other = Parts(theirs)
        var lost: [String] = []
        /// The person's version when they changed it, or else nil.
        func isMine(_ b: String, _ m: String, _ t: String) -> Bool {
            if same(m, b) || same(m, t) { return false }
            if !same(t, b) {
                let known = Set((b + m).utf8.split(separator: 0x0A).map(Array.init))
                lost += t.utf8.split(separator: 0x0A).filter { !known.contains(Array($0)) }.map { String(decoding: $0, as: UTF8.self) }
                    .filter { !$0.allSatisfy(\.isWhitespace) }
            }
            return true
        }
        var out = isMine(old.top, my.top, other.top) ? my.top : other.top
        var fromMine = Set<String>(), seen = Set<String>()
        for part in other.all + my.all + old.all where seen.insert(part.key).inserted {
            let values = [old, my, other].map { ($0.values[part.key] ?? []).joined() }
            if isMine(values[0], values[1], values[2]) { fromMine.insert(part.key) }
        }

        // What only the person has goes behind the key it follows there.
        var behind: [String: String] = [:], last = "", anchor: String?
        seen = []
        for part in my.all where seen.insert(part.key).inserted {
            if other.values[part.key] != nil {
                anchor = part.key
            } else if fromMine.contains(part.key) {
                let text = my.values[part.key, default: []].joined()
                if let anchor { behind[anchor, default: ""] += text } else { last += text }
            }
        }
        var count: [String: Int] = [:]
        for part in other.all {
            let nth = count[part.key, default: 0], isLast = nth + 1 == other.values[part.key]?.count
            count[part.key] = nth + 1
            if fromMine.contains(part.key) {
                let values = my.values[part.key] ?? []
                out += (isLast ? values.dropFirst(nth) : values.dropFirst(nth).prefix(1)).joined()
            } else {
                out += part.text
            }
            if isLast { out += behind[part.key] ?? "" }
        }
        out += last

        let hasHeader = (mine == nil) == (base == nil) ? theirs != nil : mine != nil
        guard hasHeader || !out.isEmpty else { return ("", lost) }
        let fences = (base: base?.last, mine: mine?.last, theirs: theirs?.last)
        let closing = fences.mine != nil && (fences.theirs == nil || fences.theirs == fences.base) ? fences.mine : fences.theirs
        return ("---\n" + out + (closing ?? "---\n"), lost)
    }
}
