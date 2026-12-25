import Foundation

/// The base64 form of lz-string, which Obsidian's Excalidraw plugin uses for
/// its `compressed-json` block. A Swift port of lz-string 1.5 (MIT, see
/// THIRD-PARTY-NOTICES.md). It works on UTF-16 units, as JavaScript does.
enum LZString {
    enum Failure: Error { case damaged, tooLarge }

    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

    // MARK: Compress

    static func compressToBase64(_ text: String) -> [UInt8] {
        var writer = BitWriter()
        var singles: [UInt16: Int] = [:]
        var pairs: [Int: Int] = [:]
        var unwritten: Set<UInt16> = []
        var nextCode = 3
        var width = 2
        var untilWider = 2
        /// The run being matched, and its unit while it is only one long.
        var run: Int?
        var runUnit: UInt16?

        func countDown() {
            untilWider -= 1
            if untilWider == 0 {
                untilWider = 1 << width
                width += 1
            }
        }
        func emit(_ code: Int) {
            if let unit = runUnit, unwritten.remove(unit) != nil {
                writer.write(unit < 256 ? 0 : 1, bits: width)
                writer.write(Int(unit), bits: unit < 256 ? 8 : 16)
                countDown()
            } else {
                writer.write(code, bits: width)
            }
            countDown()
        }

        for unit in text.utf16 {
            let single: Int
            if let known = singles[unit] {
                single = known
            } else {
                single = nextCode
                singles[unit] = nextCode
                unwritten.insert(unit)
                nextCode += 1
            }
            guard let code = run else {
                run = single
                runUnit = unit
                continue
            }
            let pair = code << 16 | Int(unit)
            if let longer = pairs[pair] {
                run = longer
                runUnit = nil
                continue
            }
            emit(code)
            pairs[pair] = nextCode
            nextCode += 1
            run = single
            runUnit = unit
        }
        if let run { emit(run) }
        writer.write(2, bits: width)
        return writer.finish()
    }

    private struct BitWriter {
        var out: [UInt8] = []
        var value = 0
        var filled = 0

        mutating func write(_ number: Int, bits: Int) {
            for bit in 0..<bits { push(number >> bit & 1) }
        }

        mutating func push(_ bit: Int) {
            value = value << 1 | bit
            filled += 1
            if filled == 6 {
                out.append(LZString.alphabet[value])
                value = 0
                filled = 0
            }
        }

        mutating func finish() -> [UInt8] {
            // lz-string always writes one last character, even when nothing is left over.
            repeat { push(0) } while filled != 0
            while out.count % 4 != 0 { out.append(UInt8(ascii: "=")) }
            return out
        }
    }

    // MARK: Decompress

    /// Ignores line breaks and spaces, which the plugin puts in between. The
    /// limit is for the text as UTF-8, which is what the caller will hold.
    static func decompressFromBase64(_ bytes: some Sequence<UInt8>, maximumBytes: Int) throws -> [UInt16] {
        var reader = try BitReader(bytes)
        var out: [UInt16] = []
        var bytes = 0
        /// Every known run is a range of the output. 0, 1 and 2 are commands.
        var runs: [Range<Int>] = [0..<0, 0..<0, 0..<0]
        var width = 3
        var untilWider = 4

        func countDown() {
            untilWider -= 1
            if untilWider == 0 {
                untilWider = 1 << width
                width += 1
            }
        }
        func append(_ unit: UInt16) throws {
            // Half of a pair counts for two of its four bytes.
            bytes += unit < 0x80 ? 1 : unit < 0x800 || UTF16.isSurrogate(unit) ? 2 : 3
            guard bytes <= maximumBytes else { throw Failure.tooLarge }
            out.append(unit)
        }

        guard let first = try reader.unit(command: reader.read(2)) else { return [] }
        try append(first)
        runs.append(0..<1)
        var previous = 0..<1

        while true {
            guard width <= 32 else { throw Failure.damaged }
            let code = try reader.read(width)
            let start = out.count
            if code == 2 { return out }
            if code < 2 {
                guard let unit = try reader.unit(command: code) else { throw Failure.damaged }
                try append(unit)
                runs.append(start..<start + 1)
                countDown()
            } else if code < runs.count {
                for position in runs[code] { try append(out[position]) }
            } else if code == runs.count {
                for position in previous { try append(out[position]) }
                try append(out[previous.lowerBound])
            } else {
                throw Failure.damaged
            }
            // The previous run plus the first unit of this one, side by side.
            runs.append(previous.lowerBound..<previous.upperBound + 1)
            countDown()
            previous = start..<out.count
        }
    }

    private struct BitReader {
        var sextets: [UInt8] = []
        var position = 0

        init(_ bytes: some Sequence<UInt8>) throws {
            var values = [UInt8](repeating: 255, count: 256)
            for (value, byte) in LZString.alphabet.enumerated() { values[Int(byte)] = UInt8(value) }
            for byte in bytes where ![0x0A, 0x0D, 0x20, 0x09, UInt8(ascii: "=")].contains(byte) {
                guard values[Int(byte)] < 64 else { throw Failure.damaged }
                sextets.append(values[Int(byte)])
            }
        }

        mutating func read(_ bits: Int) throws -> Int {
            var result = 0
            for bit in 0..<bits {
                guard position / 6 < sextets.count else { throw Failure.damaged }
                result |= Int(sextets[position / 6] >> (5 - position % 6) & 1) << bit
                position += 1
            }
            return result
        }

        /// The new unit that commands 0 and 1 announce, or nil for the end.
        mutating func unit(command: Int) throws -> UInt16? {
            switch command {
            case 0: return UInt16(try read(8))
            case 1: return UInt16(try read(16))
            case 2: return nil
            default: throw Failure.damaged
            }
        }
    }
}
