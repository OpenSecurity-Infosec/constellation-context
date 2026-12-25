import ContextDomain
import ContextStore
import Foundation

/// Reads what each AI may do from the app's settings file. Never writes it:
/// no tool can change a level.
///
/// An AI's name is what it calls itself, and any program the person runs could
/// use another's, or write the files directly. So this guards against
/// mistakes and is not a wall.
public struct AILevels: Sendable {
    private let settings: @Sendable () -> AIsSettings

    /// The file is read again for every question, so a change in Settings
    /// counts from the next call. Missing or damaged, it lets every AI read.
    public init(settingsURL: URL) {
        settings = {
            guard let data = try? Data(contentsOf: settingsURL), Self.hasEachKeyOnce(data),
                  let all = try? JSONDecoder().decode(ContextSettings.self, from: data) else { return AIsSettings() }
            return all.ais
        }
    }

    private init() { settings = { AIsSettings() } }

    /// Foundation keeps one of two equal keys and says nothing, so
    /// `{"may": "writes", "may": "reads"}` would be a level nobody chose.
    ///
    /// Counts instead of parsing: every key and every text has two quotes, and
    /// a key that was dropped leaves two too many in the file. The file is
    /// known to be valid JSON by then, where backslashes stand only in texts.
    static func hasEachKeyOnce(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        if let json = try? JSONSerialization.jsonObject(with: data) {
            func strings(in value: Any) -> Int {
                switch value {
                case is NSString: 1
                case let list as NSArray: list.reduce(0) { $0 + strings(in: $1) }
                // As Swift compares them: two spellings of "é" are one key.
                case let object as NSDictionary:
                    Set(object.allKeys.compactMap { $0 as? String }).count + object.allValues.reduce(0) { $0 + strings(in: $1) }
                default: 0
                }
            }
            let plain = text.replacingOccurrences(of: "\\\\", with: "", options: .literal).replacingOccurrences(of: "\\\"", with: "", options: .literal)
            return plain.utf8.count { $0 == UInt8(ascii: "\"") } == 2 * strings(in: json)
        }
        // JSONSerialization refuses numbers past its range (1e999, a
        // 400-digit integer) that JSONDecoder tolerates in keys nobody
        // reads, so a refusal here says nothing about duplicates. Scan
        // the text instead, counting no number as a number.
        var scanner = SettingsScanner(text)
        return scanner.eachKeyOnce()
    }

    /// Valid JSON with no key twice in one object, judged on the text
    /// alone: strings are read for real (escapes included, so two
    /// spellings of one key are one key, as Swift compares them) and
    /// numbers are lexemes, never converted.
    private struct SettingsScanner {
        let scalars: [Unicode.Scalar]
        var at = 0

        init(_ text: String) { scalars = Array(text.unicodeScalars) }

        mutating func eachKeyOnce() -> Bool {
            if peek == "\u{FEFF}" { at += 1 }
            guard parseValue(depth: 0) else { return false }
            skipBlank()
            return at == scalars.count
        }

        private var peek: Unicode.Scalar? { at < scalars.count ? scalars[at] : nil }

        private mutating func skipBlank() {
            while let c = peek, c == " " || c == "\t" || c == "\n" || c == "\r" { at += 1 }
        }

        private mutating func parseValue(depth: Int) -> Bool {
            guard depth <= 512 else { return false }
            skipBlank()
            guard let c = peek else { return false }
            switch c {
            case "{": return parseObject(depth: depth)
            case "[": return parseArray(depth: depth)
            case "\"": return parseString() != nil
            case "t": return parseLiteral("true")
            case "f": return parseLiteral("false")
            case "n": return parseLiteral("null")
            case "-", "0"..."9": return parseNumber()
            default: return false
            }
        }

        private mutating func parseObject(depth: Int) -> Bool {
            at += 1 // {
            skipBlank()
            if peek == "}" { at += 1; return true }
            var keys = Set<String>()
            while true {
                skipBlank()
                guard let key = parseString(), keys.insert(key).inserted else { return false }
                skipBlank()
                guard peek == ":" else { return false }
                at += 1
                guard parseValue(depth: depth + 1) else { return false }
                skipBlank()
                if peek == "," { at += 1; continue }
                guard peek == "}" else { return false }
                at += 1
                return true
            }
        }

        private mutating func parseArray(depth: Int) -> Bool {
            at += 1 // [
            skipBlank()
            if peek == "]" { at += 1; return true }
            while true {
                guard parseValue(depth: depth + 1) else { return false }
                skipBlank()
                if peek == "," { at += 1; continue }
                guard peek == "]" else { return false }
                at += 1
                return true
            }
        }

        private mutating func parseLiteral(_ word: String) -> Bool {
            for scalar in word.unicodeScalars {
                guard peek == scalar else { return false }
                at += 1
            }
            return true
        }

        private mutating func parseNumber() -> Bool {
            if peek == "-" { at += 1 }
            guard let first = peek else { return false }
            if first == "0" {
                at += 1
            } else if ("1"..."9").contains(first) {
                while let c = peek, ("0"..."9").contains(c) { at += 1 }
            } else { return false }
            if peek == "." {
                at += 1
                guard let c = peek, ("0"..."9").contains(c) else { return false }
                while let c = peek, ("0"..."9").contains(c) { at += 1 }
            }
            if let c = peek, c == "e" || c == "E" {
                at += 1
                if let sign = peek, sign == "+" || sign == "-" { at += 1 }
                guard let d = peek, ("0"..."9").contains(d) else { return false }
                while let d = peek, ("0"..."9").contains(d) { at += 1 }
            }
            return true
        }

        private mutating func parseString() -> String? {
            guard peek == "\"" else { return nil }
            at += 1
            var out = String.UnicodeScalarView()
            while let c = peek {
                at += 1
                switch c {
                case "\"": return String(out)
                case "\\":
                    guard let escaped = parseEscape() else { return nil }
                    out.append(escaped)
                default:
                    guard c.value >= 0x20 else { return nil }
                    out.append(c)
                }
            }
            return nil
        }

        private mutating func parseEscape() -> Unicode.Scalar? {
            guard let c = peek else { return nil }
            at += 1
            switch c {
            case "\"": return "\""
            case "\\": return "\\"
            case "/": return "/"
            case "b": return "\u{08}"
            case "f": return "\u{0C}"
            case "n": return "\n"
            case "r": return "\r"
            case "t": return "\t"
            case "u":
                guard let value = parseHex4() else { return nil }
                if (0xD800...0xDBFF).contains(value) {
                    guard peek == "\\" else { return nil }
                    at += 1
                    guard peek == "u" else { return nil }
                    at += 1
                    guard let low = parseHex4(), (0xDC00...0xDFFF).contains(low) else { return nil }
                    return Unicode.Scalar(0x10000 + ((value - 0xD800) << 10) + (low - 0xDC00))
                }
                guard !(0xDC00...0xDFFF).contains(value) else { return nil }
                return Unicode.Scalar(value)
            default: return nil
            }
        }

        private mutating func parseHex4() -> UInt32? {
            var value: UInt32 = 0
            for _ in 0..<4 {
                guard let c = peek else { return nil }
                at += 1
                let digit: UInt32
                switch c {
                case "0"..."9": digit = c.value - 0x30
                case "a"..."f": digit = c.value - 0x61 + 10
                case "A"..."F": digit = c.value - 0x41 + 10
                default: return nil
                }
                value = value * 16 + digit
            }
            return value
        }
    }

    /// Looks at no file.
    public static let readsOnly = AILevels()

    func grant(for agent: String?) -> AIGrant { settings().grant(for: agent) }
}
