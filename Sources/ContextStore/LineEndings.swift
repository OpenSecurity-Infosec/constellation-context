import Foundation

/// Line endings are the file's business and not the text's: two texts that
/// differ only there say the same. Notes are compared, joined and shown with
/// LF, and written with what the file has.
public enum LineEndings {
    private static let lf: UInt8 = 0x0A, cr: UInt8 = 0x0D

    /// The text with LF for every CRLF.
    public static func plain(_ text: String) -> String {
        guard hasReturns(text) else { return text }
        return String(decoding: split(Array(text.utf8)).plain, as: UTF8.self)
    }

    /// `text`, which has LF, with the endings of `file`: a line that is in
    /// both keeps its own, and a new one gets what most lines have. With no
    /// line end in `file` those of `other` count.
    public static func restored(_ text: String, like file: String, or other: String = "") -> String {
        let model = file.utf8.contains(lf) ? file : other
        guard hasReturns(model) else { return text }
        let old = split(Array(model.utf8)), new = Array(text.utf8)
        guard old.returns.contains(true) else { return text }
        let most = old.returns.count { $0 } * 2 >= old.returns.count

        // Whole lines that are the same at either end need no search.
        var head = 0, headLines = 0, at = 0
        while at < min(old.plain.count, new.count), old.plain[at] == new[at] {
            at += 1
            if new[at - 1] == lf { head = at; headLines += 1 }
        }
        var tail = 0
        at = 0
        while at < min(old.plain.count, new.count) - head, old.plain[old.plain.count - 1 - at] == new[new.count - 1 - at] {
            if new[new.count - 1 - at] == lf { tail = at }
            at += 1
        }
        let a = Array(old.plain[head..<(old.plain.count - tail)]), b = Array(new[head..<(new.count - tail)])

        /// For each line end in the new text, the one it had.
        var endings = Array(old.returns.prefix(headLines))
        var oldLine = headLines, from = 0
        for hunk in ByteDiff.hunks(from: a, to: b, by: .lines) + [.init(old: a.count..<a.count, new: b.count..<b.count)] {
            let same = b[from..<hunk.new.lowerBound].count { $0 == lf }
            endings += old.returns[oldLine..<(oldLine + same)]
            oldLine += same
            let was = a[hunk.old].count { $0 == lf }, now = b[hunk.new].count { $0 == lf }
            endings += was == now ? Array(old.returns[oldLine..<(oldLine + was)]) : Array(repeating: most, count: now)
            oldLine += was
            from = hunk.new.upperBound
        }
        endings += old.returns[oldLine...]

        var out: [UInt8] = []
        out.reserveCapacity(new.count + endings.count)
        var line = 0
        for byte in new {
            if byte == lf {
                if line < endings.count ? endings[line] : most { out.append(cr) }
                line += 1
            }
            out.append(byte)
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func hasReturns(_ text: String) -> Bool {
        let quick = text.utf8.withContiguousStorageIfAvailable { bytes in
            bytes.baseAddress.map { memchr($0, Int32(cr), bytes.count) != nil } ?? false
        }
        return quick ?? text.utf8.contains(cr)
    }

    /// The bytes with LF only, and for each line end whether it was CRLF.
    private static func split(_ bytes: [UInt8]) -> (plain: [UInt8], returns: [Bool]) {
        var plain: [UInt8] = [], returns: [Bool] = []
        plain.reserveCapacity(bytes.count)
        for (i, byte) in bytes.enumerated() {
            if byte == cr, i + 1 < bytes.count, bytes[i + 1] == lf { continue }
            if byte == lf { returns.append(i > 0 && bytes[i - 1] == cr) }
            plain.append(byte)
        }
        return (plain, returns)
    }
}
