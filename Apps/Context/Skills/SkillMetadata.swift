import ContextDomain
import ContextStore
import ContextVault
import Foundation

/// The two lines Context keeps in a skill's own front matter: the tags and
/// the folders it comes with. Every other line stays as it is.
enum SkillMetadata {
    /// The new `metadata:` lines with these tags and folders. Nil when there
    /// is no front matter, or `metadata:` is written on one line in braces:
    /// that is not changed for anyone.
    static func value(tags: [String], folders: [String], in text: String) -> PropertyValue? {
        let document = MarkdownDocument(parsing: LineEndings.plain(text))
        guard document.header != nil else { return nil }
        var lines = document.lines(for: "metadata") ?? ["metadata:"]
        let rest = lines[0].drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces)
        guard rest.isEmpty || rest == "{}" || rest.hasPrefix("#") else { return nil }
        if rest == "{}" { lines[0] = "metadata:" }
        let indent = lines.dropFirst().first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { String($0.prefix { $0 == " " || $0 == "\t" }) } ?? "  "
        guard !indent.isEmpty else { return nil }
        set(SkillFile.tagsKey, tags.joined(separator: " "), indent, in: &lines)
        set(SkillFile.foldersKey, written(folders), indent, in: &lines)
        return lines.dropFirst().contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ? .asWritten(lines) : .remove
    }

    /// A folder with a space in it needs a comma, or it would be read as two.
    private static func written(_ folders: [String]) -> String {
        let all = folders.map { $0 + "/" }
        guard folders.contains(where: { $0.contains(" ") }) else { return all.joined(separator: " ") }
        return all.count == 1 ? all[0] + "," : all.joined(separator: ", ")
    }

    private static func set(_ key: String, _ value: String, _ indent: String, in lines: inout [String]) {
        func depth(_ line: String) -> Int { line.prefix { $0 == " " || $0 == "\t" }.count }
        let line = value.isEmpty ? [] : ["\(indent)\(key): \"\(value)\""]
        guard let start = lines.indices.dropFirst().first(where: {
            depth(lines[$0]) == indent.count && lines[$0].trimmingCharacters(in: .whitespaces).split(separator: ":").first.map(String.init) == key
        }) else { return lines += line }
        var end = start + 1
        while end < lines.count, depth(lines[end]) > indent.count { end += 1 }
        lines.replaceSubrange(start..<end, with: line)
    }

    enum Addition: Equatable { case tag(String), folder(String) }

    /// What was typed after the +: `#report` or `report` is a tag, `Clients/`
    /// a folder. Nil for anything the file could not hold as such.
    static func addition(_ typed: String) -> Addition? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.hasPrefix("#"), text.hasSuffix("/") {
            let folder = SkillFile.cleanFolder(text)
            guard !folder.isEmpty, folder.count <= 200, !folder.contains(where: { "\"\\,#:\n".contains($0) }),
                  !folder.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0.hasPrefix(".") }) else { return nil }
            return .folder(folder)
        }
        let tag = SkillFile.cleanTag(text)
        guard let first = tag.first, first.isLetter, first.isASCII, tag.count <= 100, !tag.hasSuffix("/"),
              tag.allSatisfy({ $0.isLetter || $0.isNumber || "_-/".contains($0) }) else { return nil }
        return .tag(tag)
    }
}
