import ContextDomain
import Foundation

/// `numbering.xml`: how each level of each list is numbered.
struct WordNumbering {
    struct Level {
        var format = "decimal"
        var start = 1
        /// "%1.%2" is the numbers of the first two levels.
        var text: String?
        var isLegal = false
        var neverRestarts = false
        var isHidden = false
    }

    /// What paragraphs name: a list, with changes of its own.
    struct Instance {
        var list: String
        var levels: [Int: Level] = [:]
        var starts: [Int: Int] = [:]
    }

    static let levels = 0...8
    var lists: [String: [Int: Level]] = [:]
    var instances: [String: Instance] = [:]

    init() {}

    init(reading part: XMLScanner) throws {
        var part = part
        var list: String?, instance: String?, level: Int?
        try part.eachTag(root: "numbering") { scanner, tag, path in
            func value() throws -> String? { try scanner.value(.word, "val", of: tag) }
            /// Word allows 32,767; more would only make long numbers.
            func number() throws -> Int? { try value().flatMap { Int($0) }.map { min(max($0, 0), 32_767) } }
            func change(_ body: (inout Level) -> Void) {
                guard let level, Self.levels.contains(level), path.contains("lvl") else { return }
                if path.contains("abstractNum"), let list {
                    body(&lists[list, default: [:]][level, default: Level()])
                } else if path.contains("lvlOverride"), let instance {
                    body(&instances[instance, default: Instance(list: "")].levels[level, default: Level()])
                }
            }
            switch tag.name {
            case "abstractNum": list = try scanner.value(.word, "abstractNumId", of: tag)
            case "num":
                instance = try scanner.value(.word, "numId", of: tag)
            case "abstractNumId":
                if path.last == "num", let instance, let id = try value() { instances[instance] = Instance(list: id) }
            case "lvlOverride", "lvl": level = try scanner.value(.word, "ilvl", of: tag).flatMap { Int($0) }
            case "startOverride":
                let start = try number()
                if let instance, let level, Self.levels.contains(level) { instances[instance]?.starts[level] = start }
            case "start": if let start = try number() { change { $0.start = start } }
            case "numFmt": if let format = try value() { change { $0.format = format } }
            case "lvlText": if let text = try value() { change { $0.text = text } }
            case "isLgl": if try scanner.isOn(tag) { change { $0.isLegal = true } }
            case "lvlRestart": if try value() == "0" { change { $0.neverRestarts = true } }
            case "vanish": if try scanner.isOn(tag) { change { $0.isHidden = true } }
            default: break
            }
        }
    }
}

/// The number or bullet in front of each list item, as Word counts them.
struct WordListCounter {
    /// By list, not by instance: two instances of one list go on counting.
    private var counts: [String: [Int?]] = [:]
    private var started: Set<String> = []
    /// Work done, so a test can prove it stays small.
    private(set) var steps = 0

    /// Counts one item and gives its mark, with a space after it, or "".
    mutating func next(_ id: String?, level: Int, in numbering: WordNumbering) -> String {
        // 0 means "not in a list", even when the style says otherwise.
        guard let id, id != "0" else { return "" }
        let level = min(max(level, 0), 8)
        guard let instance = numbering.instances[id], let list = numbering.lists[instance.list] else { return "- " }
        func rule(_ level: Int) -> WordNumbering.Level? { instance.levels[level] ?? list[level] }
        guard let own = rule(level) else { return "- " }

        var counts = self.counts[instance.list] ?? Array(repeating: nil, count: 9)
        if started.insert(id).inserted { for restarted in instance.starts.keys { counts[restarted] = nil } }
        func start(_ level: Int) -> Int { instance.starts[level] ?? rule(level)?.start ?? 1 }
        counts[level] = counts[level].map { $0 + 1 } ?? start(level)
        for deeper in WordNumbering.levels where deeper > level && rule(deeper)?.neverRestarts != true { counts[deeper] = nil }
        self.counts[instance.list] = counts
        steps += 9

        if own.isHidden || own.format == "none" { return "" }
        guard Self.formatted(1, own.format) != nil else { return "- " }
        // Each "%n" is the number of level n; the rest is as written.
        var mark = "", isNumber = false
        for character in own.text ?? "%\(level + 1)." {
            if isNumber, let shown = character.wholeNumberValue, (1...9).contains(shown) {
                let format = own.isLegal ? "decimal" : rule(shown - 1)?.format ?? "decimal"
                mark += Self.formatted(counts[shown - 1] ?? start(shown - 1), format) ?? ""
                isNumber = false
            } else {
                if isNumber { mark += "%" }
                isNumber = character == "%"
                if !isNumber { mark.append(character) }
            }
        }
        mark = mark.trimmingCharacters(in: .whitespaces)
        return mark.isEmpty ? "" : mark + " "
    }

    /// Nil for a bullet, and for formats that aren't known here.
    private static func formatted(_ number: Int, _ format: String) -> String? {
        switch format {
        case "decimal": "\(number)"
        case "decimalZero": number < 10 ? "0\(number)" : "\(number)"
        case "lowerLetter": letters(number)
        case "upperLetter": letters(number).uppercased()
        case "lowerRoman": roman(number).lowercased()
        case "upperRoman": roman(number)
        case "none": ""
        default: nil
        }
    }

    /// a to z, then aa, bb: Word repeats the letter, up to 30 times.
    private static func letters(_ number: Int) -> String {
        guard number > 0 else { return "0" }
        let place = (number - 1) % 780
        return String(repeating: String(UnicodeScalar(UInt8(ascii: "a") + UInt8(place % 26))), count: place / 26 + 1)
    }

    private static func roman(_ number: Int) -> String {
        // Roman numbers past this only get longer.
        guard (1..<4000).contains(number) else { return "\(number)" }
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
