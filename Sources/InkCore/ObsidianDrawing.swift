import Foundation

/// The drawing block inside an Obsidian `Name.excalidraw.md` file.
///
/// The plugin writes a `## Drawing` heading (older versions `# Drawing`) and
/// then a fenced block, either `json` or `compressed-json`. Every byte outside
/// that block belongs to the user and is kept.
struct ObsidianDrawing: Sendable {
    private let before: [UInt8]
    private let block: [UInt8]
    private let after: [UInt8]
    private let isCompressed: Bool

    init(_ bytes: [UInt8]) throws {
        var lines: [Range<Int>] = []
        var start = 0
        for (index, byte) in bytes.enumerated() where byte == 0x0A {
            lines.append(start..<index)
            start = index + 1
        }
        if start < bytes.count { lines.append(start..<bytes.count) }

        func text(_ line: Int) -> String {
            guard lines[line].count < 64 else { return "" }
            return String(decoding: bytes[lines[line]], as: UTF8.self).trimmingCharacters(in: .whitespaces.union(.newlines))
        }

        // The plugin puts the drawing after everything the user wrote, so the
        // last heading that has a block under it is the real one.
        for heading in lines.indices.reversed() where ["# Drawing", "## Drawing"].contains(text(heading)) {
            var opening = heading + 1
            while opening < lines.count, lines[opening].count < 64, text(opening).isEmpty { opening += 1 }
            guard opening < lines.count, ["```json", "```compressed-json"].contains(text(opening)) else { continue }
            guard let closing = (opening + 1..<lines.count).first(where: { text($0) == "```" }) else { continue }
            let content = lines[opening + 1].lowerBound..<lines[closing].lowerBound
            before = Array(bytes[..<content.lowerBound])
            block = Array(bytes[content])
            after = Array(bytes[content.upperBound...])
            isCompressed = text(opening) == "```compressed-json"
            return
        }
        throw BoardFileError.noDrawingBlock
    }

    func json() throws -> [UInt8] {
        guard isCompressed else { return block }
        do {
            let units = try LZString.decompressFromBase64(block, maximumUnits: BoardFile.maximumBytes)
            guard let text = String(validating: units, as: UTF16.self) else {
                throw BoardFileError.damagedCompressedDrawing
            }
            return Array(text.utf8)
        } catch LZString.Failure.tooLarge {
            throw BoardFileError.tooLarge
        } catch {
            throw BoardFileError.damagedCompressedDrawing
        }
    }

    func replacing(json: [UInt8]) throws -> [UInt8] {
        guard isCompressed else { return before + json + after }
        let packed = LZString.compressToBase64(String(decoding: json, as: UTF8.self))

        // Lines of 256 characters with an empty line between them, unless the
        // file had one long line.
        func isBreak(_ byte: UInt8) -> Bool { byte == 0x0A || byte == 0x0D }
        let first = block.prefix { !isBreak($0) }
        let isOneLine = first.count > 256
        let newLine: [UInt8] = block.contains(0x0D) ? [0x0D, 0x0A] : [0x0A]
        var out = before
        for start in stride(from: 0, to: packed.count, by: isOneLine ? packed.count : 256) {
            if start > 0 { out += newLine + newLine }
            out += packed[start..<min(start + (isOneLine ? packed.count : 256), packed.count)]
        }
        // What stood between the last character and the closing fence.
        out += block.suffix(while: isBreak)
        return out + after
    }
}

private extension Array where Element == UInt8 {
    func suffix(while matches: (UInt8) -> Bool) -> ArraySlice<UInt8> {
        var start = count
        while start > 0, matches(self[start - 1]) { start -= 1 }
        return self[start...]
    }
}
