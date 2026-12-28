import ContextVault
import Foundation

/// What the person chose by hand for a page: what must not go along there, and
/// what must. Also which model they were offered to put first, so that they
/// are asked once. In a small file of the app's own: nothing is written into
/// the note.
///
/// Notes are remembered by their place in the vault. When one gets another
/// name the choices go along: told by the app, or found again by its mark.
@MainActor
final class WriterChoices {
    struct Page: Codable, Equatable {
        var takenOut: [String] = []
        var added: [String] = []
        var isEmpty: Bool { takenOut.isEmpty && added.isEmpty }
    }

    private struct Stored: Codable {
        var pages: [String: Page] = [:]
        var offered: [String]?
        /// Of the pages and of what was chosen on them, by the same keys.
        var marks: [String: WriterMark]?
    }

    static let shared = WriterChoices(file: WriterLedger.supportFolder?.appendingPathComponent("writer-pages.json"))

    private let file: URL?
    private var stored: Stored
    /// The file is there and could not be read: it is left as it is.
    private let isDamaged: Bool
    /// Notes that got another name while the app runs, the old key to the
    /// new. A page that hasn't heard of it yet still asks by the old one. Ask
    /// `now(_:)`: a new note may have the old name.
    private var went: [String: String] = [:]
    /// Notes that are not where they were, and nobody knows where they went.
    private var lost = Set<String>()
    private var followers: [Weak<WriterFrom>] = []
    private static var everyone: [Weak<WriterChoices>] = []

    /// Counts the times a note was said or found to have another name.
    private var renames = 0
    /// For tests: called when the files were looked at, before that counts.
    var whileFollowing: (() throws -> Void)?

    private struct Weak<Object: AnyObject> { weak var it: Object? }

    init(file: URL?) {
        self.file = file
        if let file, FileManager.default.fileExists(atPath: file.path) {
            let read = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
            (stored, isDamaged) = (read ?? Stored(), read == nil)
        } else {
            (stored, isDamaged) = (Stored(), false)
        }
        Self.everyone = Self.everyone.filter { $0.it != nil } + [Weak(it: self)]
    }

    /// By the vault and the note's place in it.
    static func key(_ places: WriterPlaces) -> String { key(places.vault, places.path) }
    private static func key(_ vault: BaseVault, _ path: String) -> String { vault.root.path + "\n" + path }

    /// The number of the file with this key. It reads nothing of it.
    private static func number(_ key: String) -> UInt64? { WriterMark.number(of: URL(fileURLWithPath: key.replacingOccurrences(of: "\n", with: "/"))) }

    /// What the note is called now that had this name. Nil when it never got
    /// another one, and once another file stands under this one.
    private func now(_ key: String) -> String? {
        guard let new = went[key] else { return nil }
        guard let there = Self.number(key), there != Self.number(new), there != stored.marks?[new]?.number else { return new }
        return nil
    }

    subscript(key: String) -> Page {
        get { stored.pages[now(key) ?? key] ?? Page() }
        set {
            stored.pages[now(key) ?? key] = newValue.isEmpty ? nil : newValue
            save()
            tell()
        }
    }

    /// What must not go along on this page, also by the names it had before.
    func takenOut(_ places: WriterPlaces) -> Set<String> {
        let all = self[Self.key(places)].takenOut
        guard !all.isEmpty else { return [] }
        let prefix = Self.key(places.vault, "")
        let before = went.filter { $0.key.hasPrefix(prefix) && all.contains(String($0.value.dropFirst(prefix.count))) && now($0.key) != nil }
        return Set(all).union(before.keys.map { String($0.dropFirst(prefix.count)) })
    }

    /// Changes what was chosen on a page. `marks` are those of the files that
    /// were just chosen, by their place in the vault.
    func change(_ places: WriterPlaces, marks: [String: WriterMark?], _ body: (inout Page) -> Void) {
        var all = stored.marks ?? [:]
        for (path, mark) in marks { if let mark { all[Self.key(places.vault, path)] = mark } }
        stored.marks = all
        body(&self[Self.key(places)])
        // They may have been saved since.
        Task { await followFiles(in: places.vault) }
    }

    /// Puts `path` back, whatever it was called when it was taken out.
    func putBack(_ path: String, on places: WriterPlaces) {
        let now = now(Self.key(places.vault, path)).map { String($0.dropFirst(Self.key(places.vault, "").count)) }
        change(places, marks: [:]) { page in page.takenOut.removeAll { $0 == path || $0 == now } }
    }

    /// The models the person was offered to put first, whatever they said.
    var offered: Set<String> {
        get { Set(stored.offered ?? []) }
        set {
            stored.offered = newValue.sorted()
            save()
        }
    }

    // MARK: - Every open page

    /// It is told of every change: the same note may be open in two windows.
    func add(_ follower: WriterFrom) { followers = followers.filter { $0.it != nil } + [Weak(it: follower)] }

    private func tell() { followers.forEach { $0.it?.choicesChanged() } }

    // MARK: - Another name

    /// A note was renamed in the app. By its files, so whoever renames needs
    /// to know nothing of this.
    static func renamed(_ old: URL, to new: URL) {
        for one in everyone.compactMap(\.it) {
            for key in one.remembered where old.path == key.replacingOccurrences(of: "\n", with: "/") {
                let root = String(key.prefix { $0 != "\n" })
                guard new.path.hasPrefix(root + "/") else { continue }
                one.told(key, to: root + "\n" + String(new.path.dropFirst(root.count + 1)))
            }
        }
    }

    /// The open page goes by another name.
    func pageMoved(_ old: WriterPlaces, to new: WriterPlaces) { told(Self.key(old), to: Self.key(new)) }

    /// Every place the choices speak of.
    private var remembered: Set<String> {
        stored.pages.reduce(into: Set(stored.pages.keys)) { all, page in
            let root = page.key.prefix { $0 != "\n" }
            all.formUnion((page.value.takenOut + page.value.added).map { root + "\n" + $0 })
        }
    }

    private struct Move {
        var old: String, new: String
        /// The mark of the file, when it was read again.
        var mark: WriterMark?
        /// The mark of another file that stands under the old name now.
        var left: WriterMark?
        var isTaken = false
    }

    /// The app says that a note goes by another name. It may say so late: the
    /// files were followed by then, and another note has the old name.
    private func told(_ old: String, to new: String) {
        renames += 1
        let there = Self.number(old)
        var move = Move(old: old, new: new)
        if let there, there != Self.number(new) {
            guard there != stored.marks?[old]?.number else { return }
            move.isTaken = true
        }
        moved([move])
    }

    /// All of them at once, each from how it was before any: one note may have
    /// got the name another one had.
    ///
    /// When a note that nobody knew has the old name now, what was taken out
    /// by that name stays out as well: too much is seen, too little isn't.
    private func moved(_ all: [Move]) {
        let known = remembered, moves = all.filter { $0.old != $0.new && known.contains($0.old) }
        guard !moves.isEmpty else { return }
        renames += 1
        let by = Dictionary(moves.map { ($0.old, $0) }, uniquingKeysWith: { first, _ in first }), arrived = Set(moves.map(\.new))
        func staysToo(_ move: Move) -> Bool { move.isTaken && !arrived.contains(move.old) }
        func follow(_ list: [String], _ root: String) -> [String] {
            var seen = Set<String>()
            return list.flatMap { path -> [String] in
                guard let move = by[root + path] else { return [path] }
                let new = String(move.new.dropFirst(root.count))
                return staysToo(move) ? [path, new] : [new]
            }.filter { seen.insert($0).inserted }
        }
        var before = stored.pages
        for (key, page) in before {
            let root = String(key.prefix { $0 != "\n" }) + "\n"
            before[key] = Page(takenOut: follow(page.takenOut, root), added: follow(page.added, root))
        }
        var pages = before.filter { key, _ in by[key].map(staysToo) ?? true }, marks = stored.marks ?? [:]
        for move in moves { marks[move.old] = move.left }
        for move in moves {
            marks[move.new] = move.mark ?? stored.marks?[move.old]
            guard let page = before[move.old] else { continue }
            var both = pages[move.new] ?? Page()
            both.takenOut += page.takenOut.filter { !both.takenOut.contains($0) }
            both.added += page.added.filter { !both.added.contains($0) && !both.takenOut.contains($0) }
            pages[move.new] = both
        }
        (stored.pages, stored.marks) = (pages, marks)
        lost.subtract(by.keys)
        went = went.mapValues { by[$0]?.new ?? $0 }
        for move in moves where !move.isTaken { went[move.old] = move.new }
        for key in arrived { went[key] = nil }
        save()
        tell()
    }

    /// Looks where the files are now, and keeps their marks up to date: a save
    /// makes a new file. `opened` is a page that is being opened: it may be
    /// one that nobody found.
    func followFiles(in vault: BaseVault, opened: String? = nil) async {
        let prefix = Self.key(vault, ""), marks = stored.marks ?? [:], before = renames
        let known = remembered.filter { $0.hasPrefix(prefix) }.map { (key: $0, path: String($0.dropFirst(prefix.count)), mark: marks[$0]) }
        guard !known.isEmpty else { return }
        let (fates, page) = await Task.detached(priority: .utility) {
            var fates: [WriterMark.Fate] = []
            // Again when one was renamed between two looks.
            for _ in 0..<10 {
                fates = known.map { WriterMark.fate(of: $0.path, $0.mark, in: vault) }
                if WriterMark.isOneMoment(Array(zip(known.map(\.path), fates))) { break }
            }
            return (fates, fates.contains(.gone) ? opened.flatMap { WriterMark(of: vault.url(forRelativePath: $0)) } : nil)
        }.value
        try? whileFollowing?()
        // What was seen under a name may be another note's by now: a new one
        // would get the mark of the renamed one, and lose its choices to it.
        guard renames == before else { return await followFiles(in: vault, opened: opened) }
        var isNew = false, moves: [Move] = []
        // Not what was changed meanwhile.
        for ((key, _, mark), fate) in zip(known, fates) where stored.marks?[key] == mark {
            switch fate {
            case .here(let now):
                lost.remove(key)
                guard now != mark else { continue }
                var all = stored.marks ?? [:]
                all[key] = now
                (stored.marks, isNew) = (all, true)
            case .moved(let path, let now, let left): moves.append(Move(old: key, new: prefix + path, mark: now, left: left, isTaken: left != nil))
            case .gone: lost.insert(key)
            }
        }
        moved(moves)
        if isNew { save() }
        if let opened, let page { match([opened: page], in: vault) }
    }

    /// Whether one of these files is one that nobody found, by its bytes: a
    /// program that syncs makes a new file under the new name.
    func match(_ files: [String: WriterMark], in vault: BaseVault) {
        guard !lost.isEmpty else { return }
        let marks = stored.marks ?? [:]
        for key in lost {
            guard key.hasPrefix(Self.key(vault, "")), let old = marks[key], old.size > 0,
                  let found = files.first(where: { $0.value.hash == old.hash && Self.key(vault, $0.key) != key }) else { continue }
            moved([Move(old: key, new: Self.key(vault, found.key), mark: found.value)])
        }
    }

    private func save() {
        // Only what is still spoken of.
        let all = remembered
        stored.marks = stored.marks?.filter { all.contains($0.key) }
        guard let file, !isDamaged, let data = try? JSONEncoder().encode(stored) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
