import Foundation

/// Finds the names of clients in a text, so that a page about one client is
/// never written from a page about another. It looks for too much rather than
/// too little: a page left out by mistake is seen in the list and can be
/// explained, a name in the wrong letter can't be taken back.
public struct ClientNames: Sendable {
    private struct Name: Sendable {
        var name: String
        /// Letters and digits only, folded: "Nord Lys AS" is "nordlysas".
        var squeezed: [UInt8]
        /// The first word of a longer name, when it says enough by itself:
        /// "Larkspur" for "Larkspur Logistics". As written, because it counts
        /// only with its capital.
        var short: String?
    }

    private let names: [Name]
    public var all: [String] { names.map(\.name) }

    public init(_ list: [String]) {
        var seen = Set<[UInt8]>(), names: [Name] = []
        for raw in list {
            let name = Self.plain(raw)
            let words = Self.words(name)
            let squeezed = Array(words.map(\.folded).joined().utf8)
            // One letter or two would be found everywhere.
            guard squeezed.count > 2, seen.insert(squeezed).inserted else { continue }
            let first = words.first
            let short = words.count > 1 && (first?.folded.count ?? 0) >= 5 && !Self.common.contains(first?.folded ?? "") ? first?.asWritten : nil
            names.append(Name(name: name, squeezed: squeezed, short: short))
        }
        self.names = names
    }

    /// "[[Larkspur Logistics|Larkspur]]" and "client/larkspur" as a name.
    public static func plain(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'#"))
        if name.hasPrefix("[["), name.hasSuffix("]]") {
            name = String(name.dropFirst(2).dropLast(2))
            if let bar = name.firstIndex(of: "|") { name = String(name[..<bar]) }
            if let hash = name.firstIndex(of: "#") { name = String(name[..<hash]) }
        }
        if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
        if name.lowercased().hasSuffix(".md") { name = String(name.dropLast(3)) }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// The clients that `text` names, by the names given to `init`.
    public func found(in text: String) -> Set<String> {
        guard !names.isEmpty else { return [] }
        let words = Self.words(text)
        var joined: [UInt8] = [], starts: [Bool] = [], wordOf: [Int] = []
        for (number, word) in words.enumerated() {
            for (index, byte) in word.folded.utf8.enumerated() {
                joined.append(byte)
                starts.append(index == 0)
                wordOf.append(number)
            }
        }
        let written = Set(words.map(\.asWritten))
        var found = Set<String>()
        for name in names {
            if let short = name.short, written.contains(short) || written.contains(short.uppercased()) || written.contains(short + "s") {
                found.insert(name.name)
            } else if Self.contains(name.squeezed, in: joined, starts: starts, wordOf: wordOf) {
                found.insert(name.name)
            }
        }
        return found
    }

    private static func contains(_ name: [UInt8], in text: [UInt8], starts: [Bool], wordOf: [Int]) -> Bool {
        guard name.count <= text.count, let first = name.first else { return false }
        for at in 0...(text.count - name.count) where text[at] == first {
            guard text[at..<(at + name.count)].elementsEqual(name) else { continue }
            let end = at + name.count
            if name.count >= 6 {
                // From the start of a word on ("Larkspur's", "larkspurvpn"),
                // or inside one word ("mylarkspur"). Not from the middle of a
                // word into the next.
                if starts[at] || wordOf[at] == wordOf[end - 1] { return true }
            } else if starts[at] {
                // A short name is a word of its own, or "Acmes".
                if end == text.count || starts[end] { return true }
                if text[end] == UInt8(ascii: "s"), end + 1 == text.count || starts[end + 1] { return true }
            }
        }
        return false
    }

    private struct Word {
        var asWritten: String
        var folded: String
    }

    private static func words(_ text: String) -> [Word] {
        text.split { !($0.isLetter || $0.isNumber) }.map {
            let word = String($0)
            return Word(asWritten: word, folded: word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased())
        }
    }

    /// First words that many names share and that say nothing alone.
    private static let common: Set<String> = [
        "north", "south", "northern", "southern", "eastern", "western", "first", "second", "third", "national", "international", "united",
        "american", "european", "british", "general", "global", "group", "royal", "saint", "blue", "green", "black", "white", "silver", "golden",
        "great", "grand", "little", "department", "ministry", "university", "college", "hospital", "bank", "insurance", "company", "city",
        "county", "state", "republic", "central", "public", "digital", "security", "health", "school", "institute", "church", "museum",
        "smart", "super", "today", "modern", "community", "foundation", "association", "society", "office", "agency", "council", "people",
    ]
}
