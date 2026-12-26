import Foundation

/// Reads JSON for the one thing Foundation keeps quiet about: a key that
/// stands twice in one object. Only for text Foundation could already read.
struct JSONKeyWalk {
    /// Where a key stands a second time: the keys that lead there, and itself.
    private(set) var repeated: [[String]] = []
    /// False when the text couldn't be followed to its end.
    private(set) var isComplete = false
    /// Every value at the wanted place, in the order of the file.
    private(set) var found: [JSONValue] = []

    private let bytes: [UInt8]
    private let wanted: [String]
    private var at = 0
    private var path: [String] = []

    init(_ data: Data, wanted: [String] = []) {
        bytes = Array(data)
        self.wanted = wanted
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { at = 3 }
        isComplete = value() && next() == nil
    }

    /// The next byte that isn't a space.
    private mutating func next() -> UInt8? {
        while at < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) { at += 1 }
        return at < bytes.count ? bytes[at] : nil
    }

    private mutating func take(_ character: Character) -> Bool {
        guard next() == character.asciiValue else { return false }
        at += 1
        return true
    }

    private mutating func value() -> Bool {
        switch next() {
        case UInt8(ascii: "{"): return object()
        case UInt8(ascii: "["): return array()
        case UInt8(ascii: "\""): return text() != nil
        case nil: return false
        default:
            let start = at
            while at < bytes.count, !Array(",]} \t\r\n".utf8).contains(bytes[at]) { at += 1 }
            return at > start
        }
    }

    private mutating func object() -> Bool {
        at += 1
        if take("}") { return true }
        var seen: Set<String> = []
        repeat {
            guard next() == UInt8(ascii: "\""), let range = text(), take(":"),
                  let key = try? JSONDecoder().decode(String.self, from: Data(bytes[range])), next() != nil else { return false }
            path.append(key)
            defer { path.removeLast() }
            if !seen.insert(key).inserted { repeated.append(path) }
            let start = at
            guard value() else { return false }
            if path == wanted, let value = try? JSONDecoder().decode(JSONValue.self, from: Data(bytes[start..<at])) { found.append(value) }
        } while take(",")
        return take("}")
    }

    private mutating func array() -> Bool {
        at += 1
        if take("]") { return true }
        // Not a key: what is in a list is never at a place made of keys only.
        path.append("[]")
        defer { path.removeLast() }
        repeat { guard value() else { return false } } while take(",")
        return take("]")
    }

    /// Past a text, quotes and all.
    private mutating func text() -> Range<Int>? {
        let start = at
        at += 1
        while at < bytes.count, bytes[at] != UInt8(ascii: "\"") { at += bytes[at] == UInt8(ascii: "\\") ? 2 : 1 }
        guard at < bytes.count else { return nil }
        at += 1
        return start..<at
    }
}
