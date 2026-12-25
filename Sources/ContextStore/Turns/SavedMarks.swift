import Foundation

extension Workspace {
    /// Where words a turn has saved are in `text`, which is what the editor
    /// shows and may be ahead of the file: UTF-16 ranges, in order. Words
    /// edited since are left out, and so are deletions, which left nothing to
    /// point at. Reads no disk.
    public static func savedMarks(of changes: Set<Int>, for path: String, in text: String, turn: AgentTurn) -> [NSRange] {
        var text = text
        text.makeContiguousUTF8()
        let bytes = Array(text.utf8)
        let ranges = turn.saves.filter { $0.path == path && !changes.isDisjoint(with: $0.changes) }.flatMap { save -> [Range<Int>] in
            let edits = save.inverse.map { ByteEdit(range: $0.spot.range, replacement: Array($0.original), changes: $0.changes) }
            guard let after = save.after else { return [] }
            return TextMerge.rebase(edits, from: turn.text(after), to: bytes, joined: false)
                .filter { !$0.conflicts && !$0.range.isEmpty && !changes.isDisjoint(with: $0.changes) }
                .map(\.range)
        }
        return ranges.sorted { $0.lowerBound < $1.lowerBound }.map { utf16Range($0, in: text) }
    }
}
