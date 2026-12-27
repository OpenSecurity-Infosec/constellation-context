import ContextDomain
import ContextSQLite
import ContextVault
import Foundation

/// One file as the live map draws it: a dot, the tags it hangs on and where
/// it links to. No text of the note.
public struct MapItem: Equatable, Sendable {
    public var path: String
    public var title: String
    /// As written, without `#`.
    public var tags: [String]
    /// Link targets as written, without alias or heading.
    public var links: [String]

    public init(path: String, title: String, tags: [String] = [], links: [String] = []) {
        (self.path, self.title, self.tags, self.links) = (path, title, tags, links)
    }
}

public struct MapItems: Equatable, Sendable {
    /// Sorted by path, so that the same vault always gives the same map.
    public var items: [MapItem]
    /// More files than were asked for. Only the newest are in `items`.
    public var isTruncated: Bool

    public init(items: [MapItem], isTruncated: Bool = false) { (self.items, self.isTruncated) = (items, isTruncated) }
}

extension IndexReader {
    /// Every file an AI could be given now, with its tags and links. Each goes
    /// through the same check as a search answer for an AI, so what is private,
    /// or on the person's list, is not there: no name, no tag, no link of it.
    ///
    /// Throws `HiddenListError` when nobody can say what the person hid. It
    /// looks at every file, so it lets a waiting search go first now and then.
    public func mapItems(limit: Int = 20_000) async throws -> MapItems {
        _ = try vault.hiddenFromAIs()
        guard var checks = newChecks() else { throw HiddenListError.unreadable }
        return try await call { call in
            let (all, tags, links) = try read(call) { db in
                let rows = try db.query(
                    """
                    SELECT \(Self.columns), i.id FROM item i WHERE i.companion = 0 AND i.hidden = 0
                     ORDER BY coalesce(i.opened, i.modified) DESC, i.id LIMIT ?
                    """, bindings: [.int(Int64(limit) + 1)]).map { (row: Row($0), id: $0.int(at: 10) ?? 0) }
                func lists(_ sql: String) throws -> [Int64: [String]] {
                    var lists: [Int64: [String]] = [:]
                    for row in try db.query(sql) {
                        guard let id = row.int(at: 0), let text = row.text(at: 1) else { continue }
                        lists[id, default: []].append(text)
                    }
                    return lists
                }
                return (rows, try lists("SELECT item, text FROM prop WHERE key = 'tag'"), try lists("SELECT source, target FROM link"))
            }
            let isTruncated = all.count > limit
            let rows = all.prefix(limit)

            var items: [MapItem] = []
            items.reserveCapacity(rows.count)
            for start in stride(from: 0, to: rows.count, by: 50) {
                try Task.checkCancellation()
                let part = rows[start..<min(start + 50, rows.count)]
                try loadCompanions(of: part.map(\.row.hash), call, &checks)
                for (row, id) in part {
                    guard let shown = try await recheck(row, call, &checks) else { continue }
                    if let record = shown.record {
                        // Not as the index has it: changed since, or with
                        // passages the person left out.
                        items.append(MapItem(
                            path: shown.item.path, title: shown.item.title,
                            tags: record.props.filter { $0.key == "tag" }.map(\.text), links: record.links))
                    } else {
                        items.append(MapItem(path: shown.item.path, title: shown.item.title, tags: tags[id] ?? [], links: links[id] ?? []))
                    }
                }
                await Task.yield()
            }
            return MapItems(items: items.sorted { $0.path < $1.path }, isTruncated: isTruncated)
        }
    }
}
