import ContextDomain
import Foundation

/// Whether Word shows something. Once a part is not shown, nothing in it is.
enum WordVisibility {
    case shown
    /// Word hides it or has deleted it.
    case hidden
    /// Can't tell. Left out like `hidden`, but the file says so.
    case unsure
}

extension XMLScanner {
    /// A Word on/off value: `<w:vanish/>` is on, `w:val="0"` is off. Anything
    /// odd counts as on, since on is what hides.
    func isOn(_ tag: Tag) throws -> Bool {
        try !["0", "false", "off"].contains(value(.word, "val", of: tag) ?? "1")
    }

    /// Every element below the root that isn't an old value kept by tracked
    /// changes, with the names above it.
    mutating func eachTag(root: String, _ body: (XMLScanner, XMLScanner.Tag, [String]) throws -> Void) throws {
        var path: [String] = []
        var skipFrom: Int?
        while let event = try next() {
            switch event {
            case .start(let tag):
                if path.isEmpty { guard tag.space == .word, tag.name == root else { throw DocumentError.unreadable } }
                if skipFrom == nil {
                    if tag.space == .word, tag.name.hasSuffix("Change") {
                        skipFrom = path.count
                    } else if tag.space == .word, !path.isEmpty {
                        try body(self, tag, path)
                    }
                }
                path.append(tag.name)
            case .end:
                path.removeLast()
                if skipFrom == path.count { skipFrom = nil }
            case .text: break
            }
        }
    }
}

/// `styles.xml`: which styles hide text, and which are headings.
struct WordStyles {
    enum Kind: String { case paragraph, character, table, numbering }

    private struct Style {
        var kind: Kind
        var basedOn: String?
        var hides: Bool?
        var isHeading: Bool?
        /// Two styles with one id, or one that contradicts itself.
        var isDoubtful = false
    }

    private var styles: [String: Style] = [:]
    /// Ids without regard to case, for a reference that fits no id exactly.
    private var folded: [String: String] = [:]
    private var defaults: [Kind: String] = [:]
    private var known: [String: (visibility: WordVisibility, isHeading: Bool)] = [:]
    private(set) var hidesEverything = false

    init() {}

    init(reading part: XMLScanner) throws {
        var part = part
        var current: String?
        var toggles: Set<String> = []
        try part.eachTag(root: "styles") { scanner, tag, path in
            switch tag.name {
            case "style":
                current = nil
                guard let id = try scanner.value(.word, "styleId", of: tag) else { return }
                let kind = try scanner.value(.word, "type", of: tag).flatMap(Kind.init) ?? .paragraph
                if styles[id] == nil { styles[id] = Style(kind: kind) } else { styles[id]?.isDoubtful = true }
                folded[id.lowercased()] = id
                if let mark = try scanner.value(.word, "default", of: tag), !["0", "false", "off"].contains(mark) {
                    defaults[kind] = id
                }
                if Self.isHeading(id) { styles[id]?.isHeading = true }
                current = id
            case "rPr": toggles = []
            case "vanish", "specVanish":
                let hides = try scanner.isOn(tag)
                // Twice in one place isn't valid, and could mean either.
                if !toggles.insert(tag.name).inserted, let current { styles[current]?.isDoubtful = true }
                if path.contains("docDefaults") {
                    hidesEverything = hidesEverything || hides
                } else if let current {
                    // A table style can hide only some cells. Any counts.
                    let hidAlready = styles[current]?.hides == true
                    styles[current]?.hides = hides || hidAlready
                }
            case "basedOn":
                let base = try scanner.value(.word, "val", of: tag)
                if let current { styles[current]?.basedOn = base }
            case "name":
                let isHeading = Self.isHeading(try scanner.value(.word, "val", of: tag))
                if let current, isHeading { styles[current]?.isHeading = true }
            case "outlineLvl":
                if let current, let level = try scanner.value(.word, "val", of: tag).flatMap({ Int($0) }) {
                    styles[current]?.isHeading = (0...8).contains(level)
                }
            default: break
            }
        }
        // In order, so a loop always comes out the same.
        for id in styles.keys.sorted() { resolve(id) }
    }

    /// What the style, or the nearest style above it that says, decides.
    /// Each style is visited a few times at most, however long the chain.
    private mutating func resolve(_ id: String) {
        var chain: [String] = []
        var seen: Set<String> = []
        var next: String? = id
        while let step = next, known[step] == nil, let style = styles[step], seen.insert(step).inserted {
            chain.append(step)
            next = style.basedOn.flatMap { find($0) }
        }
        var visibility = WordVisibility.shown, isHeading = false
        if let next, let above = known[next] {
            (visibility, isHeading) = above
        } else if next != nil {
            // A loop. Word breaks it somewhere; one hiding style hides all.
            if chain.contains(where: { styles[$0]?.hides == true }) {
                for step in chain { known[step] = (.unsure, false) }
                return
            }
        }
        for step in chain.reversed() {
            guard let style = styles[step] else { continue }
            if let hides = style.hides { visibility = hides ? .hidden : .shown }
            if style.isDoubtful { visibility = .unsure }
            isHeading = style.isHeading ?? isHeading
            known[step] = (visibility, isHeading)
        }
    }

    private func find(_ id: String) -> String? { styles[id] == nil ? folded[id.lowercased()] : id }

    /// The style named, or the default one when the name is missing or wrong.
    private func resolved(_ id: String?, _ kind: Kind) -> (visibility: WordVisibility, isHeading: Bool)? {
        (id.flatMap { find($0) } ?? defaults[kind]).flatMap { known[$0] }
    }

    func isHeading(_ id: String?) -> Bool { resolved(id, .paragraph)?.isHeading ?? Self.isHeading(id) }

    func visibility(of id: String?, _ kind: Kind) -> WordVisibility { resolved(id, kind)?.visibility ?? .shown }

    /// Whether styles hide a run that says nothing about it itself.
    func visibility(run: String?, inside others: [WordVisibility]) -> WordVisibility {
        if hidesEverything { return .hidden }
        // Two hiding styles cancel out in Word, sometimes.
        let hiding = ([visibility(of: run, .character)] + others).filter { $0 != .shown }
        return hiding.count > 1 ? .unsure : hiding.first ?? .shown
    }

    private static func isHeading(_ name: String?) -> Bool {
        guard let name, name.utf8.count <= 40 else { return false }
        let plain = name.lowercased().filter { $0.isLetter || $0.isNumber }
        return plain == "title" || (plain.hasPrefix("heading") && plain.count == 8 && plain.last?.isNumber == true)
    }
}

enum WordNumbering {
    /// numId, then level, then the number format ("bullet", "decimal").
    typealias Formats = [String: [Int: String]]

    static func read(_ part: XMLScanner) throws -> Formats {
        var part = part
        var lists: [String: [Int: String]] = [:]
        var result: Formats = [:]
        var list: String?, number: String?, level: Int?
        try part.eachTag(root: "numbering") { scanner, tag, path in
            switch tag.name {
            case "abstractNum": list = try scanner.value(.word, "abstractNumId", of: tag)
            case "lvl": level = try scanner.value(.word, "ilvl", of: tag).flatMap { Int($0) }
            case "numFmt":
                if path.contains("abstractNum"), let list, let level, (0...8).contains(level) {
                    lists[list, default: [:]][level] = try scanner.value(.word, "val", of: tag)
                }
            case "num": number = try scanner.value(.word, "numId", of: tag)
            case "abstractNumId":
                if path.contains("num"), let number, let id = try scanner.value(.word, "val", of: tag) {
                    result[number] = lists[id]
                }
            default: break
            }
        }
        return result
    }
}

enum WordSettings {
    /// Headers for even pages are kept in the file but not shown without
    /// this. Nil when the value makes no sense.
    static func hasEvenPages(_ part: XMLScanner) throws -> Bool? {
        var part = part
        var result: Bool? = false
        try part.eachTag(root: "settings") { scanner, tag, path in
            guard tag.name == "evenAndOddHeaders", path.count == 1 else { return }
            switch try scanner.value(.word, "val", of: tag, limit: .max) {
            case nil, "1", "true", "on": result = true
            case "0", "false", "off": result = false
            default: result = nil
            }
        }
        return result
    }
}

/// The number or bullet in front of each list item.
struct WordListCounter {
    private var counts: [String: [Int]] = [:]
    /// Work done, so a test can prove it stays small.
    private(set) var steps = 0

    mutating func prefix(list: String?, level: Int, formats: WordNumbering.Formats) -> String {
        // 0 means "not in a list", even when the style says otherwise.
        guard let list, list != "0" else { return "" }
        let level = min(max(level, 0), 8)
        guard let format = formats[list]?[level] else { return "- " }
        if format == "none" { return "" }
        guard ["decimal", "lowerLetter", "upperLetter", "lowerRoman", "upperRoman"].contains(format) else { return "- " }
        var counts = self.counts[list] ?? Array(repeating: 0, count: 9)
        counts[level] += 1
        for deeper in (level + 1)..<10 where deeper < 9 { counts[deeper] = 0 }
        steps += 9 - level
        self.counts[list] = counts
        let number = counts[level]
        return switch format {
        case "lowerLetter": "\(Self.letters(number)). "
        case "upperLetter": "\(Self.letters(number).uppercased()). "
        case "lowerRoman": "\(Self.roman(number).lowercased()). "
        case "upperRoman": "\(Self.roman(number)). "
        default: "\(number). "
        }
    }

    private static func letters(_ number: Int) -> String {
        var rest = number
        var text: [UInt8] = []
        while rest > 0 {
            rest -= 1
            text.append(UInt8(ascii: "a") + UInt8(rest % 26))
            rest /= 26
        }
        return String(decoding: text.reversed(), as: UTF8.self)
    }

    private static func roman(_ number: Int) -> String {
        // Roman numbers past this only get longer.
        guard number < 4000 else { return "\(number)" }
        var rest = number
        var text = ""
        for (value, mark) in [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"),
                              (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
            while rest >= value {
                text += mark
                rest -= value
            }
        }
        return text
    }
}
