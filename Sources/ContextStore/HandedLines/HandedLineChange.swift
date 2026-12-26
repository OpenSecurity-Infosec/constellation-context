import ContextDomain
import Foundation

enum HandedLineChange {
    /// An insertion as an edit can say it: the fewest words before that place
    /// that are in the note only once, otherwise the lines after it, or both. Words
    /// that reach into a password can't be named.
    static func make(adding new: String, at place: Int, in bytes: [UInt8]) -> AgentReplacement? {
        let secrets = BlackOut.cover(String(decoding: bytes, as: UTF8.self)).spots.map(\.source)
        func isOnlyOne(_ range: Range<Int>) -> Bool {
            guard !range.isEmpty, !secrets.contains(where: { $0.overlaps(range) }) else { return false }
            let found = TextSearch.matches(of: Array(bytes[range]), in: bytes).filter { start in
                !secrets.contains { $0.overlaps(start..<(start + range.count)) }
            }
            return found == [range.lowerBound]
        }
        func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        func isSpace(_ i: Int) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) }

        // Word by word at first, then ever more lines at once.
        var starts: [Int] = [], at = place, lines = 1
        while at > 0, starts.count < 12 {
            at -= 1
            if !isSpace(at), at == 0 || isSpace(at - 1) { starts.append(at) }
        }
        while at > 0 {
            var left = lines
            while at > 0, left > 0 {
                at -= 1
                if at == 0 || bytes[at - 1] == 0x0A { left -= 1 }
            }
            starts.append(at)
            lines *= 2
        }
        if starts.last != 0 { starts.append(0) }
        if let start = starts.first(where: { isOnlyOne($0..<place) }) {
            return AgentReplacement(find: text(start..<place), replace: text(start..<place) + new)
        }
        var ends: [Int] = []
        at = place
        lines = 1
        while at < bytes.count {
            var left = lines
            while at < bytes.count, left > 0 {
                at += 1
                if at < bytes.count, bytes[at] == 0x0A { left -= 1 }
            }
            let end = at < bytes.count && at > place && bytes[at - 1] == 0x0D ? at - 1 : at
            if isOnlyOne(place..<end) { return AgentReplacement(find: text(place..<end), replace: new + text(place..<end)) }
            ends.append(end)
            lines *= 2
        }
        for i in 0..<(ends.isEmpty ? 0 : max(starts.count, ends.count)) {
            let start = starts[min(i, starts.count - 1)], end = ends[min(i, ends.count - 1)]
            if isOnlyOne(start..<end) { return AgentReplacement(find: text(start..<end), replace: text(start..<place) + new + text(place..<end)) }
        }
        return nil
    }
}
