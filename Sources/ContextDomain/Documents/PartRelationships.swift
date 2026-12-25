import Foundation

/// One line of a `.rels` part: how an Office file says which part is which.
/// Names such as `word/header1.xml` are only a habit.
package struct PartRelationship {
    package let id: String
    /// The last word of the type: "styles", "header", "officeDocument".
    package let type: String
    /// The part's name in the zip. Nil when it points outside the file.
    package let target: String?
}

extension ZipDirectory {
    /// The part the package names as the document. Nil when it names none it
    /// holds, or several. A file with no `_rels/.rels` uses the usual name.
    package func mainPart(_ meter: UnpackMeter) throws -> String? {
        guard let entry = try entry(named: "_rels/.rels") else { return "word/document.xml" }
        let all = try Self.relationships(unpack(entry, limit: Self.largestPackageRelationships, meter: meter), folder: "")
        let mains = all.filter { $0.type == "officeDocument" }
        return mains.count == 1 ? mains[0].target : nil
    }

    /// Nil when the part has no relationships at all.
    package func relationships(of part: String, limit: Int, meter: UnpackMeter) throws -> [PartRelationship]? {
        let folders = part.split(separator: "/").dropLast().map { $0 + "/" }.joined()
        let name = "\(folders)_rels/\(part.dropFirst(folders.count)).rels"
        guard let entry = try entry(named: name) else { return nil }
        return try Self.relationships(unpack(entry, limit: limit, meter: meter), folder: folders)
    }

    private static func relationships(_ bytes: [UInt8], folder: String) throws -> [PartRelationship] {
        var scanner = try XMLScanner(bytes)
        var result: [PartRelationship] = []
        var ids: Set<String> = []
        var depth = 0
        while let event = try scanner.next() {
            switch event {
            case .start(let tag):
                depth += 1
                if depth == 1 {
                    guard tag.space == .package, tag.name == "Relationships" else { throw DocumentError.unreadable }
                }
                guard depth == 2, tag.space == .package, tag.name == "Relationship" else { break }
                guard let id = try scanner.value(.none, "Id", of: tag), ids.insert(id).inserted,
                      let type = try scanner.value(.none, "Type", of: tag),
                      let target = try scanner.value(.none, "Target", of: tag, limit: .max)
                else { throw DocumentError.unreadable }
                let isInside = try (scanner.value(.none, "TargetMode", of: tag) ?? "Internal") == "Internal"
                result.append(PartRelationship(
                    id: id, type: type.split(separator: "/").last.map(String.init) ?? "",
                    target: isInside ? resolve(target, in: folder) : nil))
            case .end: depth -= 1
            case .text: break
            }
        }
        return result
    }

    private static func resolve(_ target: String, in folder: String) -> String? {
        guard let target = target.removingPercentEncoding else { return nil }
        var path: [Substring] = []
        for step in ((target.hasPrefix("/") ? "" : folder) + target).split(separator: "/") {
            if step == ".." {
                guard path.popLast() != nil else { return nil }
            } else if step != "." { path.append(step) }
        }
        return path.isEmpty ? nil : key(path.joined(separator: "/"))
    }
}
