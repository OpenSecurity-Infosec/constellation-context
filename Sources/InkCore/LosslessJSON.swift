import Foundation

/// JSON that is written back exactly as it was read: keys keep their order and
/// numbers keep their digits. `JSONValue` holds every number as a `Double`,
/// which is right for drawing and wrong for saving someone else's file.
public enum LosslessJSON: Equatable, Sendable {
    public struct Member: Equatable, Sendable {
        public var key: String
        public var value: LosslessJSON

        public init(key: String, value: LosslessJSON) {
            self.key = key
            self.value = value
        }

        public static func == (first: Member, second: Member) -> Bool {
            ExactText(first.key) == ExactText(second.key) && first.value == second.value
        }
    }

    case null
    case bool(Bool)
    /// The number as written in the file, such as `1e3` or `9007199254740993`.
    case number(String)
    case string(String)
    case array([LosslessJSON])
    case object([Member])

    /// Text is compared byte for byte, and numbers as they are written.
    public static func == (first: LosslessJSON, second: LosslessJSON) -> Bool {
        switch (first, second) {
        case (.null, .null): true
        case (.bool(let first), .bool(let second)): first == second
        case (.number(let first), .number(let second)): first == second
        case (.string(let first), .string(let second)): ExactText(first) == ExactText(second)
        case (.array(let first), .array(let second)): first == second
        case (.object(let first), .object(let second)): first == second
        default: false
        }
    }

    public subscript(key: String) -> LosslessJSON? {
        guard case .object(let members) = self else { return nil }
        return members.first { ExactText($0.key) == ExactText(key) }?.value
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let literal) = self { return Double(literal) }
        return nil
    }

    public var arrayValue: [LosslessJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    /// Sets a key where it already stands, or adds it at the end. `nil` removes it.
    mutating func set(_ key: String, _ value: LosslessJSON?) {
        guard case .object(var members) = self else { return }
        let index = members.firstIndex { ExactText($0.key) == ExactText(key) }
        switch (index, value) {
        case (let index?, let value?): members[index].value = value
        case (let index?, nil): members.remove(at: index)
        case (nil, let value?): members.append(Member(key: key, value: value))
        case (nil, nil): return
        }
        self = .object(members)
    }
}

// MARK: - JSONValue

extension LosslessJSON {
    /// Keys are sorted, so the same value always gives the same text.
    init(_ value: JSONValue) throws {
        switch value {
        case .null: self = .null
        case .bool(let value): self = .bool(value)
        case .number(let value):
            guard value.isFinite else { throw BoardFileError.unwritableNumber }
            if let whole = Int(exactly: value), abs(whole) <= 1 << 53 {
                self = .number(String(whole))
            } else {
                self = .number(value.description)
            }
        case .string(let value): self = .string(value)
        case .array(let values): self = .array(try values.map { try LosslessJSON($0) })
        case .object(let values):
            self = .object(try values.sorted { $0.key < $1.key }.map {
                Member(key: $0.key, value: try LosslessJSON($0.value))
            })
        }
    }

    /// The same value for drawing and editing. Numbers become `Double`. Of two
    /// keys that Swift takes for one, only the first is here.
    var jsonValue: JSONValue {
        switch self {
        case .null: return .null
        case .bool(let value): return .bool(value)
        case .number(let literal): return .number(Double(literal) ?? 0)
        case .string(let value): return .string(value)
        case .array(let values): return .array(values.map(\.jsonValue))
        case .object(let members):
            return .object(Dictionary(members.map { ($0.key, $0.value.jsonValue) }, uniquingKeysWith: { first, _ in first }))
        }
    }

    // MARK: - Three-way edit

    /// Applies the change from `old` to `new` and touches nothing else.
    ///
    /// `old` and `new` come from the same codec, before and after an edit. What
    /// the codec left out, filled in or rounded is the same in both, so it is
    /// not a change and the file keeps what it had.
    func applying(from old: JSONValue, to new: JSONValue) throws -> LosslessJSON {
        if old == new { return self }
        switch (self, old, new) {
        case (.object(let members), .object(let oldFields), .object(let newFields)):
            func exact(_ fields: [String: JSONValue]) -> [ExactText: JSONValue] {
                Dictionary(uniqueKeysWithValues: fields.map { (ExactText($0.key), $0.value) })
            }
            let oldFields = exact(oldFields)
            var remaining = exact(newFields)
            var result: [Member] = []
            result.reserveCapacity(members.count)
            for member in members {
                let key = ExactText(member.key)
                let newValue = remaining.removeValue(forKey: key)
                guard let newValue else {
                    // Not in `old` either: the codec never understood it.
                    if oldFields[key] == nil { result.append(member) }
                    continue
                }
                let value = if let oldValue = oldFields[key] {
                    try member.value.applying(from: oldValue, to: newValue)
                } else {
                    try LosslessJSON(newValue)
                }
                result.append(Member(key: member.key, value: value))
            }
            for (key, value) in remaining.sorted(by: { $0.key.text < $1.key.text }) where oldFields[key] != value {
                result.append(Member(key: key.text, value: try LosslessJSON(value)))
            }
            return .object(result)

        case (.array(let items), .array(let oldItems), .array(let newItems)):
            if (oldItems + newItems).allSatisfy({ $0.objectValue != nil }) {
                return .array(try Self.applyingByID(items, from: oldItems, to: newItems))
            }
            let areNumbers = oldItems.allSatisfy { $0.numberValue != nil }
            // The codec reads the first two numbers of a point. Keep any others.
            if areNumbers, items.count > oldItems.count, oldItems.count == newItems.count {
                let read = LosslessJSON.array(Array(items[..<oldItems.count]))
                return .array((try read.applying(from: old, to: new).arrayValue ?? []) + items[oldItems.count...])
            }
            // The codec makes up a pressure for every point that has none. Write
            // them only when a real one comes after them.
            if areNumbers, items.count < oldItems.count, newItems.count >= items.count, let filler = oldItems.last,
               (oldItems[items.count...] + newItems[items.count...]).allSatisfy({ $0 == filler }) {
                return try applying(
                    from: .array(Array(oldItems[..<items.count])), to: .array(Array(newItems[..<items.count]))
                )
            }
            guard items.count == oldItems.count else { return try LosslessJSON(new) }
            return .array(try Self.applyingInPlace(items, from: oldItems, to: newItems))

        default:
            return try LosslessJSON(new)
        }
    }

    /// Lists without ids, such as points. What is the same at both ends is kept
    /// as it was written, so adding or removing a point leaves the others alone.
    private static func applyingInPlace(
        _ items: [LosslessJSON], from old: [JSONValue], to new: [JSONValue]
    ) throws -> [LosslessJSON] {
        if old.count == new.count {
            return try items.indices.map { try items[$0].applying(from: old[$0], to: new[$0]) }
        }
        let shorter = min(old.count, new.count)
        var start = 0
        while start < shorter, old[start] == new[start] { start += 1 }
        var end = 0
        while end < shorter - start, old[old.count - 1 - end] == new[new.count - 1 - end] { end += 1 }
        return items[..<start] + (try new[start..<new.count - end].map { try LosslessJSON($0) }) + items[(items.count - end)...]
    }

    /// Elements, and the `boundElements` lists inside them. Items are matched
    /// by id, so a new order or a removed item does not mix two of them up.
    private static func applyingByID(
        _ items: [LosslessJSON], from old: [JSONValue], to new: [JSONValue]
    ) throws -> [LosslessJSON] {
        func id(_ value: JSONValue) -> ExactText { ExactText(value["id"]?.stringValue ?? "") }

        // Which item in the file each old item was read from. The codec skips
        // items it cannot read, so the two lists can differ in length.
        var origin: [Int?] = Array(items.indices)
        if items.count != old.count {
            var byID = Dictionary(grouping: items.indices, by: { ExactText(items[$0]["id"]?.stringValue ?? "") })
                .mapValues { ArraySlice($0) }
            origin = old.map { byID[id($0)]?.popFirst() }
        }
        var oldByID = Dictionary(grouping: old.indices, by: { id(old[$0]) }).mapValues { ArraySlice($0) }
        var result = try new.map { item -> LosslessJSON in
            guard let position = oldByID[id(item)]?.popFirst(), let source = origin[position] else {
                return try LosslessJSON(item)
            }
            return try items[source].applying(from: old[position], to: item)
        }
        let understood = Set(origin.compactMap { $0 })
        result += items.indices.filter { !understood.contains($0) }.map { items[$0] }
        return result
    }
}

// MARK: - Writing

extension LosslessJSON {
    /// Writes the way `JSON.stringify` does. An empty indent gives one line.
    func encoded(indent: String = "", newLine: String = "\n") -> [UInt8] {
        var out: [UInt8] = []
        write(into: &out, indent: Array(indent.utf8), lineEnd: Array(newLine.utf8), depth: 0)
        return out
    }

    private func write(into out: inout [UInt8], indent: [UInt8], lineEnd: [UInt8], depth: Int) {
        func newLine(_ depth: Int) {
            guard !indent.isEmpty else { return }
            out += lineEnd
            for _ in 0..<depth { out += indent }
        }
        switch self {
        case .null: out += "null".utf8
        case .bool(let value): out += (value ? "true" : "false").utf8
        case .number(let literal): out += literal.utf8
        case .string(let value): Self.write(value, into: &out)
        case .array(let values):
            out.append(UInt8(ascii: "["))
            for (index, value) in values.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                newLine(depth + 1)
                value.write(into: &out, indent: indent, lineEnd: lineEnd, depth: depth + 1)
            }
            if !values.isEmpty { newLine(depth) }
            out.append(UInt8(ascii: "]"))
        case .object(let members):
            out.append(UInt8(ascii: "{"))
            for (index, member) in members.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                newLine(depth + 1)
                Self.write(member.key, into: &out)
                out.append(UInt8(ascii: ":"))
                if !indent.isEmpty { out.append(UInt8(ascii: " ")) }
                member.value.write(into: &out, indent: indent, lineEnd: lineEnd, depth: depth + 1)
            }
            if !members.isEmpty { newLine(depth) }
            out.append(UInt8(ascii: "}"))
        }
    }

    private static func write(_ string: String, into out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        for byte in string.utf8 {
            switch byte {
            case UInt8(ascii: "\""): out += "\\\"".utf8
            case UInt8(ascii: "\\"): out += "\\\\".utf8
            case 0x08: out += "\\b".utf8
            case 0x09: out += "\\t".utf8
            case 0x0A: out += "\\n".utf8
            case 0x0C: out += "\\f".utf8
            case 0x0D: out += "\\r".utf8
            case 0..<0x20: out += ((byte < 0x10 ? "\\u000" : "\\u00") + String(byte, radix: 16)).utf8
            default: out.append(byte)
            }
        }
        out.append(UInt8(ascii: "\""))
    }
}

// MARK: - Reading

extension LosslessJSON {
    /// Deeper than any drawing, and shallow enough for a small thread's stack.
    static let maximumDepth = 128
    /// Stops a small file of empty lists from filling memory.
    static let maximumValues = 5_000_000

    /// Throws unless `init(parsing:)` would read this back as it is: the same
    /// limits, numbers that are JSON, and no key twice in one object.
    func checkReadable(depth: Int = 0, values: inout Int) throws {
        values += 1
        guard depth <= Self.maximumDepth, values <= Self.maximumValues else { throw BoardFileError.tooComplex }
        switch self {
        case .number(let literal):
            var parser = Parser(bytes: Array(literal.utf8))
            guard (try? parser.number()) != nil, parser.current == nil else { throw BoardFileError.unwritableNumber }
        case .array(let items): for item in items { try item.checkReadable(depth: depth + 1, values: &values) }
        case .object(let members):
            guard Set(members.map { ExactText($0.key) }).count == members.count else { throw BoardFileError.repeatedKey }
            for member in members { try member.value.checkReadable(depth: depth + 1, values: &values) }
        default: break
        }
    }

    /// `maximumItems` is for a list at the top. A drawing's own list of shapes
    /// always has a limit.
    init(parsing bytes: [UInt8], maximumItems: Int? = nil) throws {
        var parser = Parser(bytes: bytes)
        parser.itemLimit = maximumItems
        self = try parser.document()
    }

    private struct Parser {
        let bytes: [UInt8]
        var position = 0
        var values = 0
        /// For the next list only.
        var itemLimit: Int?

        init(bytes: [UInt8]) { self.bytes = bytes }

        var current: UInt8? { position < bytes.count ? bytes[position] : nil }

        func failure() -> BoardFileError { .malformedJSON(offset: position) }

        mutating func document() throws -> LosslessJSON {
            let result = try value(depth: 0)
            skipSpace()
            guard position == bytes.count else { throw failure() }
            return result
        }

        mutating func skipSpace() {
            while let byte = current, byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 {
                position += 1
            }
        }

        mutating func take(_ character: Unicode.Scalar) -> Bool {
            guard current == UInt8(ascii: character) else { return false }
            position += 1
            return true
        }

        mutating func word(_ word: StaticString, _ result: LosslessJSON) throws -> LosslessJSON {
            for byte in "\(word)".utf8 {
                guard current == byte else { throw failure() }
                position += 1
            }
            return result
        }

        mutating func value(depth: Int) throws -> LosslessJSON {
            values += 1
            guard depth <= LosslessJSON.maximumDepth, values <= LosslessJSON.maximumValues else {
                throw BoardFileError.tooComplex
            }
            skipSpace()
            switch current {
            case UInt8(ascii: "{"): return try object(depth: depth)
            case UInt8(ascii: "["): return try array(depth: depth)
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): return try word("true", .bool(true))
            case UInt8(ascii: "f"): return try word("false", .bool(false))
            case UInt8(ascii: "n"): return try word("null", .null)
            default: return try number()
            }
        }

        mutating func object(depth: Int) throws -> LosslessJSON {
            position += 1
            var members: [Member] = []
            var seen: [ExactText: Int] = [:]
            skipSpace()
            if take("}") { return .object([]) }
            repeat {
                skipSpace()
                guard current == UInt8(ascii: "\"") else { throw failure() }
                let key = ExactText(try string())
                skipSpace()
                guard take(":") else { throw failure() }
                // Counted while reading, before a million of them fill memory.
                if depth == 0, key == ExactText("elements") { itemLimit = BoardFile.maximumShapes }
                let value = try value(depth: depth + 1)
                // A repeated key: the last one counts, as in JavaScript.
                if let index = seen[key] {
                    members[index].value = value
                } else {
                    seen[key] = members.count
                    members.append(Member(key: key.text, value: value))
                }
                skipSpace()
            } while take(",")
            guard take("}") else { throw failure() }
            return .object(members)
        }

        mutating func array(depth: Int) throws -> LosslessJSON {
            position += 1
            var items: [LosslessJSON] = []
            let limit = itemLimit ?? .max
            itemLimit = nil
            skipSpace()
            if take("]") { return .array([]) }
            repeat {
                guard items.count < limit else { throw BoardFileError.tooManyShapes }
                items.append(try value(depth: depth + 1))
                skipSpace()
            } while take(",")
            guard take("]") else { throw failure() }
            return .array(items)
        }

        mutating func digits() throws {
            let start = position
            while let byte = current, (0x30...0x39).contains(byte) { position += 1 }
            guard position > start else { throw failure() }
        }

        mutating func number() throws -> LosslessJSON {
            let start = position
            _ = take("-")
            if !take("0") { try digits() }
            if take(".") { try digits() }
            if take("e") || take("E") {
                if !take("+") { _ = take("-") }
                try digits()
            }
            let literal = String(decoding: bytes[start..<position], as: UTF8.self)
            guard let value = Double(literal), value.isFinite else { throw failure() }
            return .number(literal)
        }

        mutating func string() throws -> String {
            position += 1
            var out: [UInt8] = []
            while let byte = current {
                position += 1
                switch byte {
                case UInt8(ascii: "\""):
                    guard let result = String(validating: out, as: UTF8.self) else { throw failure() }
                    return result
                case UInt8(ascii: "\\"):
                    try escape(into: &out)
                case 0..<0x20:
                    throw failure()
                default:
                    out.append(byte)
                }
            }
            throw failure()
        }

        mutating func escape(into out: inout [UInt8]) throws {
            guard let byte = current else { throw failure() }
            position += 1
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(byte)
            case UInt8(ascii: "b"): out.append(0x08)
            case UInt8(ascii: "f"): out.append(0x0C)
            case UInt8(ascii: "n"): out.append(0x0A)
            case UInt8(ascii: "r"): out.append(0x0D)
            case UInt8(ascii: "t"): out.append(0x09)
            case UInt8(ascii: "u"):
                var units = [try hex()]
                if UTF16.isLeadSurrogate(units[0]), take("\\"), take("u") { units.append(try hex()) }
                // Half of a surrogate pair cannot be kept in a Swift string, so
                // refuse the file and leave it as it is.
                guard let text = String(validating: units, as: UTF16.self) else { throw failure() }
                out += text.utf8
            default: throw failure()
            }
        }

        mutating func hex() throws -> UInt16 {
            var result: UInt16 = 0
            for _ in 0..<4 {
                guard let byte = current, let digit = Character(UnicodeScalar(byte)).hexDigitValue else {
                    throw failure()
                }
                result = result << 4 | UInt16(digit)
                position += 1
            }
            return result
        }
    }
}
