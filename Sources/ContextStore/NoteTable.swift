import ContextDomain
import Foundation

/// A pad's notes in memory, found by id or by file, with the ones that need
/// something kept apart. A pad may have ten thousand notes, and what is asked
/// for on each key or each save must not go through all of them.
struct NoteTable {
    private let edits: PlanEdits

    init(edits: PlanEdits) { self.edits = edits }

    mutating func releaseEdits() {
        for id in dirty { edits.setPending(false, for: id) }
    }

    private var all: [UUID: NoteStore.Entry] = [:]
    /// By the full path of the file.
    private(set) var byPath: [String: UUID] = [:]
    /// Notes with text that isn't in their file.
    private(set) var dirty: Set<UUID> = []
    /// Notes whose file has to be looked at again.
    private(set) var inDoubt: Set<UUID> = []
    /// The notes not in the trash, newest first, but for `touched`.
    private var live: [ContextNote]?
    private var touched: Set<UUID> = []
    /// No live note expires before this.
    private var soonest = Date.distantFuture

    var count: Int { all.count }
    var values: Dictionary<UUID, NoteStore.Entry>.Values { all.values }

    subscript(id: UUID) -> NoteStore.Entry? {
        get { all[id] }
        _modify {
            let path = all[id]?.path
            defer { changed(id, from: path) }
            yield &all[id]
        }
    }

    private mutating func changed(_ id: UUID, from old: String?) {
        let entry = all[id], path = entry?.path
        if old != path {
            if let old, byPath[old] == id { byPath[old] = nil }
            if let path { byPath[path] = id }
        }
        if entry?.dirty == true {
            if dirty.insert(id).inserted { edits.setPending(true, for: id) }
        } else if dirty.remove(id) != nil {
            edits.setPending(false, for: id)
        }
        if entry?.doubt.map({ !$0.isSettled }) == true { inDoubt.insert(id) } else { inDoubt.remove(id) }
        if live != nil { touched.insert(id) }
    }

    /// Notes in no trash that haven't expired, newest first.
    mutating func liveNotes(at now: Date) -> [ContextNote] {
        if live == nil || touched.count > 32 {
            live = nil
            live = all.values.lazy.map(\.note).filter { !$0.isTrashed }.sorted { $0.updatedAt > $1.updatedAt }
            soonest = live?.lazy.compactMap(\.expiresAt).min() ?? .distantFuture
        } else {
            for id in touched {
                if let old = live?.firstIndex(where: { $0.id == id }) { live?.remove(at: old) }
                guard let note = all[id]?.note, !note.isTrashed else { continue }
                var low = 0, high = live?.count ?? 0
                while low < high {
                    let middle = (low + high) / 2
                    if let other = live?[middle], other.updatedAt > note.updatedAt { low = middle + 1 } else { high = middle }
                }
                live?.insert(note, at: low)
                if let expires = note.expiresAt { soonest = min(soonest, expires) }
            }
        }
        touched = []
        let notes = live ?? []
        return now < soonest ? notes : notes.filter { $0.expiresAt.map { $0 > now } ?? true }
    }
}
