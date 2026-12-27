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
    /// new. A page that hasn't heard of it yet still asks by the old one.
    private var went: [String: String] = [:]
    /// Notes that are not where they were, and nobody knows where they went.
    private var lost = Set<String>()
    private var followers: [Weak<WriterFrom>] = []
    private static var everyone: [Weak<WriterChoices>] = []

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

    subscript(key: String) -> Page {
        get { stored.pages[key] ?? went[key].flatMap { stored.pages[$0] } ?? Page() }
        set {
            stored.pages[key] = newValue.isEmpty ? nil : newValue
            save()
            tell()
        }
    }

    /// What must not go along on this page, also by the names it had before.
    func takenOut(_ places: WriterPlaces) -> Set<String> {
        let all = self[Self.key(places)].takenOut
        guard !all.isEmpty else { return [] }
        let prefix = Self.key(places.vault, "")
        return Set(all).union(went.filter { $0.key.hasPrefix(prefix) && all.contains(String($0.value.dropFirst(prefix.count))) }.map { String($0.key.dropFirst(prefix.count)) })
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
        let now = went[Self.key(places.vault, path)].map { String($0.dropFirst(Self.key(places.vault, "").count)) }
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
                one.moved(key, to: root + "\n" + String(new.path.dropFirst(root.count + 1)))
            }
        }
    }

    /// The open page goes by another name.
    func pageMoved(_ old: WriterPlaces, to new: WriterPlaces) { moved(Self.key(old), to: Self.key(new)) }

    /// Every place the choices speak of.
    private var remembered: Set<String> {
        stored.pages.reduce(into: Set(stored.pages.keys)) { all, page in
            let root = page.key.prefix { $0 != "\n" }
            all.formUnion((page.value.takenOut + page.value.added).map { root + "\n" + $0 })
        }
    }

    /// `isThere`: another file stands under the old name now. What was taken
    /// out by that name stays out as well: too much is seen, too little isn't.
    private func moved(_ old: String, to new: String, _ mark: WriterMark? = nil, left: WriterMark? = nil, isThere: Bool = false) {
        guard old != new, remembered.contains(old) else { return }
        let root = old.prefix { $0 != "\n" }, before = String(old.dropFirst(root.count + 1)), after = String(new.dropFirst(root.count + 1))
        func follow(_ list: inout [String]) {
            guard let at = list.firstIndex(of: before) else { return }
            if isThere { list.insert(after, at: at + 1) } else { list[at] = after }
            var seen = Set<String>()
            list = list.filter { seen.insert($0).inserted }
        }
        for key in stored.pages.keys where key.hasPrefix(root + "\n") {
            guard var page = stored.pages[key] else { continue }
            follow(&page.takenOut)
            follow(&page.added)
            stored.pages[key] = page
        }
        if let page = stored.pages[old] {
            var both = stored.pages[new] ?? Page()
            both.takenOut += page.takenOut.filter { !both.takenOut.contains($0) }
            both.added += page.added.filter { !both.added.contains($0) && !both.takenOut.contains($0) }
            stored.pages[new] = both
            if !isThere { stored.pages[old] = nil }
        }
        var marks = stored.marks ?? [:]
        marks[new] = mark ?? marks[old]
        marks[old] = left
        stored.marks = marks
        lost.remove(old)
        if !isThere {
            for (key, value) in went where value == old { went[key] = new }
            went[old] = new
        }
        went[new] = nil
        save()
        tell()
    }

    /// Looks where the files are now, and keeps their marks up to date: a save
    /// makes a new file. `opened` is a page that is being opened: it may be
    /// one that nobody found.
    func followFiles(in vault: BaseVault, opened: String? = nil) async {
        let prefix = Self.key(vault, ""), marks = stored.marks ?? [:]
        let known = remembered.filter { $0.hasPrefix(prefix) }.map { (key: $0, path: String($0.dropFirst(prefix.count)), mark: marks[$0]) }
        guard !known.isEmpty else { return }
        let (fates, page) = await Task.detached(priority: .utility) {
            let fates = known.map { ($0.key, $0.mark, WriterMark.fate(of: $0.path, $0.mark, in: vault)) }
            let isAnyGone = fates.contains { $0.2 == .gone }
            return (fates, isAnyGone ? opened.flatMap { WriterMark(of: vault.url(forRelativePath: $0)) } : nil)
        }.value
        var isNew = false
        // Not what was changed meanwhile.
        for (key, mark, fate) in fates where stored.marks?[key] == mark {
            switch fate {
            case .here(let now):
                lost.remove(key)
                guard now != mark else { continue }
                var all = stored.marks ?? [:]
                all[key] = now
                (stored.marks, isNew) = (all, true)
            case .moved(let path, let now, let left): moved(key, to: prefix + path, now, left: left, isThere: left != nil)
            case .gone: lost.insert(key)
            }
        }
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
            moved(key, to: Self.key(vault, found.key), found.value)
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
