import Foundation

/// The namespaces that matter in an Office file. An element counts by its
/// namespace, never by its prefix, or words Word ignores would pass for text.
package enum XMLSpace: Equatable, Sendable {
    /// No namespace.
    case none
    case word, math, compatibility, relationships, package
    /// Pictures and shapes, which can hold text boxes.
    case drawing
    /// Charts and diagrams, whose words are in parts that aren't read.
    case embedded
    /// Microsoft's later additions.
    case microsoft
    case other

    init(_ name: String) {
        let old = "http://schemas.openxmlformats.org/", strict = "http://purl.oclc.org/ooxml/"
        let microsoft = "http://schemas.microsoft.com/office/"
        switch name {
        case "": self = .none
        case old + "wordprocessingml/2006/main", strict + "wordprocessingml/main": self = .word
        case old + "officeDocument/2006/math", strict + "officeDocument/math": self = .math
        case old + "officeDocument/2006/relationships", strict + "officeDocument/relationships": self = .relationships
        case old + "package/2006/relationships": self = .package
        case old + "markup-compatibility/2006": self = .compatibility
        case old + "drawingml/2006/main", strict + "drawingml/main",
             old + "drawingml/2006/picture", strict + "drawingml/picture",
             old + "drawingml/2006/wordprocessingDrawing", strict + "drawingml/wordprocessingDrawing",
             microsoft + "word/2010/wordprocessingShape", microsoft + "word/2010/wordprocessingGroup",
             microsoft + "word/2010/wordprocessingCanvas", microsoft + "word/2010/wordprocessingInk",
             microsoft + "word/2010/wordprocessingDrawing", microsoft + "drawing/2010/main",
             "urn:schemas-microsoft-com:vml", "urn:schemas-microsoft-com:office:office",
             "urn:schemas-microsoft-com:office:word":
            self = .drawing
        default:
            if name.hasPrefix(old + "drawingml/") || name.hasPrefix(strict + "drawingml/") || name.contains("chartex") {
                self = .embedded
            } else {
                self = name.hasPrefix(microsoft) ? .microsoft : .other
            }
        }
    }
}

/// Reads XML from a stranger one tag at a time. Apple's `XMLParser` is not
/// used because it can't be stopped, and compares every attribute with every
/// other: one 800 KB tag kept it busy for 18 seconds.
///
/// It refuses what an Office file never has: a document type (so there are
/// no entities to expand), deep nesting, undeclared prefixes, other encodings.
package struct XMLScanner {
    package struct Attribute {
        let prefix: String
        let space: XMLSpace
        let name: String
        let value: Range<Int>
    }

    package struct Tag {
        package let space: XMLSpace
        package let name: String
        let attributes: [Attribute]
    }

    package enum Event {
        case start(Tag)
        /// Comes for `<a/>` too.
        case end
        /// Get the words with `text(_:)`, only when they are wanted. Long
        /// text comes as several of these.
        case text(Text)
    }

    package struct Text {
        let range: Range<Int>
        let isLiteral: Bool
    }

    package static let largestDepth = 100
    static let largestName = 256
    static let maximumAttributes = 200
    static let largestPiece = 65_536
    /// How many events pass between two checks for cancelling.
    package static let checkEvery = 512

    private let bytes: [UInt8]
    private var at = 0
    private var events = 0
    private var open: [(name: Range<Int>, declared: [String])] = []
    private var spaces: [String: [XMLSpace]] = ["": [.none]]
    private var mustClose = false
    private var sawRoot = false

    package init(_ input: [UInt8]) throws {
        bytes = try Self.utf8(input)
    }

    /// Everything after this works on UTF-8, so no check can be dodged by
    /// writing the same thing in another encoding.
    private static func utf8(_ input: [UInt8]) throws -> [UInt8] {
        var bytes = input
        let isWide = [[0xFF, 0xFE], [0xFE, 0xFF], [0x3C, 0], [0, 0x3C]].contains(Array(input.prefix(2)))
        if isWide {
            guard input.count % 2 == 0 else { throw DocumentError.unreadable }
            let isLittle = input[0] == 0xFF || input[0] == 0x3C
            var units: [UInt16] = []
            units.reserveCapacity(input.count / 2)
            for i in stride(from: input[0] >= 0xFE ? 2 : 0, to: input.count, by: 2) {
                let first = UInt16(input[i]), second = UInt16(input[i + 1])
                units.append(isLittle ? second << 8 | first : first << 8 | second)
            }
            guard let text = String(validating: units, as: UTF16.self) else { throw DocumentError.unreadable }
            bytes = Array(text.utf8)
        } else {
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
            guard String(validating: bytes, as: UTF8.self) != nil else { throw DocumentError.unreadable }
        }
        guard bytes.allSatisfy({ $0 >= 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) else {
            throw DocumentError.unreadable
        }
        if bytes.starts(with: Array("<?xml".utf8)) {
            // It must not claim to be something else.
            let line = String(decoding: bytes.prefix(while: { $0 != 0x3E }), as: UTF8.self).lowercased()
            if let claim = line.range(of: "encoding") {
                let name = line[claim.upperBound...].drop { " \t\r\n='\"".contains($0) }.prefix { !" \t\r\n'\"?".contains($0) }
                let allowed = isWide ? ["utf-16", "utf-16le", "utf-16be"] : ["utf-8", "utf8", "us-ascii", "ascii"]
                guard allowed.contains(String(name)) else { throw DocumentError.unreadable }
            }
        }
        return bytes
    }

    /// Nil at the end of a well-formed part.
    package mutating func next() throws -> Event? {
        events += 1
        if events % Self.checkEvery == 0 { try Task.checkCancellation() }
        if mustClose {
            mustClose = false
            close()
            return .end
        }
        while at < bytes.count {
            guard bytes[at] == UInt8(ascii: "<") else {
                let start = at
                // Long text comes in pieces, never cut inside a character or
                // an entity, so that cancelling is noticed between them.
                var isInEntity = false
                while at < bytes.count, bytes[at] != UInt8(ascii: "<") {
                    if at - start >= Self.largestPiece, !isInEntity, bytes[at] & 0xC0 != 0x80 { break }
                    if bytes[at] == UInt8(ascii: "&") { isInEntity = true }
                    if bytes[at] == UInt8(ascii: ";") { isInEntity = false }
                    at += 1
                }
                if at - start >= Self.largestPiece { try Task.checkCancellation() }
                if !open.isEmpty { return .text(Text(range: start..<at, isLiteral: false)) }
                guard bytes[start..<at].allSatisfy(Self.isSpace) else { throw DocumentError.unreadable }
                continue
            }
            if starts("<!--") {
                try skip(past: "-->", from: at + 4)
            } else if starts("<![CDATA["), !open.isEmpty {
                let start = at + 9
                try skip(past: "]]>", from: start)
                return .text(Text(range: start..<(at - 3), isLiteral: true))
            } else if starts("<!") {
                throw DocumentError.unreadable
            } else if starts("<?") {
                try skip(past: "?>", from: at + 2)
            } else if starts("</") {
                at += 2
                let name = try readName()
                skipSpace()
                guard at < bytes.count, bytes[at] == UInt8(ascii: ">"), let last = open.last,
                      bytes[last.name] == bytes[name] else { throw DocumentError.unreadable }
                at += 1
                close()
                return .end
            } else {
                return .start(try readTag())
            }
        }
        guard open.isEmpty, sawRoot else { throw DocumentError.unreadable }
        return nil
    }

    /// The attribute in that namespace, or nil. Ids and settings are short; a
    /// huge one, looked up again and again, could keep the Mac busy.
    package func value(_ space: XMLSpace, _ name: String, of tag: Tag, limit: Int = 512) throws -> String? {
        guard let found = tag.attributes.first(where: { $0.space == space && $0.name == name }) else { return nil }
        guard found.value.count <= limit else { throw DocumentError.unreadable }
        return try string(found.value)
    }

    package func text(_ text: Text) throws -> String {
        text.isLiteral ? String(decoding: bytes[text.range], as: UTF8.self) : try string(text.range)
    }

    /// What a prefix stands for here, as `mc:Choice` needs.
    package func space(ofPrefix prefix: String) -> XMLSpace? { spaces[prefix]?.last }

    // MARK: - Pieces

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D }

    private func starts(_ mark: StaticString) -> Bool {
        let count = mark.utf8CodeUnitCount
        guard at + count <= bytes.count else { return false }
        return (0..<count).allSatisfy { bytes[at + $0] == mark.utf8Start[$0] }
    }

    private mutating func skipSpace() { while at < bytes.count, Self.isSpace(bytes[at]) { at += 1 } }

    private mutating func skip(past mark: StaticString, from start: Int) throws {
        at = start
        while at < bytes.count {
            if bytes[at] == mark.utf8Start[0], starts(mark) {
                at += mark.utf8CodeUnitCount
                return
            }
            at += 1
        }
        throw DocumentError.unreadable
    }

    private mutating func readName() throws -> Range<Int> {
        let start = at
        while at < bytes.count, at - start <= Self.largestName {
            let byte = bytes[at]
            let isLetter = (0x61...0x7A).contains(byte) || (0x41...0x5A).contains(byte) || byte == 0x5F || byte >= 0x80
            let isLater = (0x30...0x3A).contains(byte) || byte == 0x2D || byte == 0x2E
            guard isLetter || (at > start && isLater) else { break }
            at += 1
        }
        guard at > start, at - start <= Self.largestName else { throw DocumentError.unreadable }
        return start..<at
    }

    private func split(_ name: Range<Int>) throws -> (prefix: String, name: String) {
        guard let colon = bytes[name].firstIndex(of: UInt8(ascii: ":")) else {
            return ("", String(decoding: bytes[name], as: UTF8.self))
        }
        let rest = bytes[(colon + 1)..<name.upperBound]
        guard !rest.isEmpty, !rest.contains(UInt8(ascii: ":")) else { throw DocumentError.unreadable }
        return (String(decoding: bytes[name.lowerBound..<colon], as: UTF8.self), String(decoding: rest, as: UTF8.self))
    }

    private mutating func readTag() throws -> Tag {
        guard !(open.isEmpty && sawRoot), open.count < Self.largestDepth else { throw DocumentError.unreadable }
        sawRoot = true
        at += 1
        let whole = try readName()
        var raw: [(prefix: String, name: String, value: Range<Int>)] = []
        while true {
            let before = at
            skipSpace()
            guard at < bytes.count else { throw DocumentError.unreadable }
            if bytes[at] == UInt8(ascii: ">") { at += 1; break }
            if starts("/>") { at += 2; mustClose = true; break }
            guard at > before, raw.count < Self.maximumAttributes else { throw DocumentError.unreadable }
            let (prefix, name) = try split(readName())
            skipSpace()
            guard starts("=") else { throw DocumentError.unreadable }
            at += 1
            skipSpace()
            guard at < bytes.count, bytes[at] == 0x22 || bytes[at] == 0x27 else { throw DocumentError.unreadable }
            let quote = bytes[at]
            at += 1
            let start = at
            while at < bytes.count, bytes[at] != quote, bytes[at] != UInt8(ascii: "<") { at += 1 }
            guard at < bytes.count, bytes[at] == quote else { throw DocumentError.unreadable }
            raw.append((prefix, name, start..<at))
            at += 1
        }

        var declared: [String] = []
        for item in raw where item.prefix == "xmlns" || (item.prefix.isEmpty && item.name == "xmlns") {
            let prefix = item.prefix.isEmpty ? "" : item.name
            guard !declared.contains(prefix) else { throw DocumentError.unreadable }
            declared.append(prefix)
            spaces[prefix, default: []].append(XMLSpace(try string(item.value)))
        }
        open.append((whole, declared))

        var attributes: [Attribute] = []
        for item in raw where item.prefix != "xmlns" && !(item.prefix.isEmpty && item.name == "xmlns") {
            let space: XMLSpace
            if item.prefix.isEmpty { space = .none } else if item.prefix == "xml" { space = .other } else {
                guard let known = spaces[item.prefix]?.last else { throw DocumentError.unreadable }
                space = known
            }
            // The same attribute twice, or once under each of two prefixes.
            guard !attributes.contains(where: {
                $0.name == item.name && ($0.prefix == item.prefix || ($0.space == space && space != .other && space != .microsoft))
            }) else { throw DocumentError.unreadable }
            attributes.append(Attribute(prefix: item.prefix, space: space, name: item.name, value: item.value))
        }
        let (prefix, name) = try split(whole)
        guard let space = spaces[prefix]?.last else { throw DocumentError.unreadable }
        return Tag(space: space, name: name, attributes: attributes)
    }

    private mutating func close() {
        for prefix in open.removeLast().declared { spaces[prefix]?.removeLast() }
    }

    /// Text with `&amp;` and the like replaced. Any other entity is refused.
    private func string(_ range: Range<Int>) throws -> String {
        guard bytes[range].contains(UInt8(ascii: "&")) else { return String(decoding: bytes[range], as: UTF8.self) }
        var result: [UInt8] = []
        result.reserveCapacity(range.count)
        var i = range.lowerBound
        while i < range.upperBound {
            guard bytes[i] == UInt8(ascii: "&") else {
                result.append(bytes[i])
                i += 1
                continue
            }
            // The longest is "&#x10FFFF;". Leading zeros are allowed a little room.
            let limit = min(i + 16, range.upperBound)
            guard let end = bytes[i..<limit].firstIndex(of: UInt8(ascii: ";")) else { throw DocumentError.unreadable }
            let name = String(decoding: bytes[(i + 1)..<end], as: UTF8.self)
            switch name {
            case "amp": result.append(UInt8(ascii: "&"))
            case "lt": result.append(UInt8(ascii: "<"))
            case "gt": result.append(UInt8(ascii: ">"))
            case "quot": result.append(UInt8(ascii: "\""))
            case "apos": result.append(UInt8(ascii: "'"))
            default:
                let number = name.hasPrefix("#x") ? UInt32(name.dropFirst(2), radix: 16)
                    : name.hasPrefix("#") ? UInt32(name.dropFirst()) : nil
                guard let number, number >= 0x20 || [9, 10, 13].contains(number), let scalar = Unicode.Scalar(number)
                else { throw DocumentError.unreadable }
                result.append(contentsOf: String(Character(scalar)).utf8)
            }
            i = end + 1
        }
        return String(decoding: result, as: UTF8.self)
    }
}
