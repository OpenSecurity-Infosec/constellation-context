import ContextDomain
import Foundation
import Testing

@Suite struct LineIndexTests {
    @Test func lfStarts() {
        let index = LineIndex(text: "one\ntwo\nthree")
        #expect(index.starts == [0, 4, 8])
        #expect(index.lineCount == 3)
        #expect(index.line(ofUTF16Offset: 3) == 0)
        #expect(index.line(ofUTF16Offset: 4) == 1)
        #expect(index.line(ofUTF16Offset: 13) == 2)
    }

    @Test func crlfIsOneBreak() {
        let index = LineIndex(text: "a\r\nb\r\nc")
        #expect(index.starts == [0, 3, 6])
        #expect(index.contentRange(ofLine: 0, in: Array("a\r\nb\r\nc".utf16))?.length == 1)
    }

    @Test func crAloneIsABreak() {
        let index = LineIndex(text: "a\rb\rc")
        #expect(index.starts == [0, 2, 4])
    }

    @Test func trailingBreakMakesEmptyLastLine() {
        let index = LineIndex(text: "a\n")
        #expect(index.starts == [0, 2])
        #expect(index.line(ofUTF16Offset: 2) == 1)
        #expect(LineIndex(text: "").starts == [0])
    }

    @Test func lineColumnCountsUTF16() {
        let index = LineIndex(text: "ab\nc\u{1F600}d")
        let place = index.lineColumn(ofUTF16Offset: 5) // the emoji's second unit + 1
        #expect(place.line == 2)
        #expect(place.column == 3)
    }

    @Test func updatedMatchesRebuildForRandomEdits() {
        var seed: UInt64 = 0x1234_5678_9ABC_DEF0
        func next() -> UInt64 {
            seed &+= 0x9E37_79B9_7F4A_7C15
            var z = seed
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        let alphabet: [UInt16] = [97, 98, 10, 13, 32, 9]
        var units: [UInt16] = [97, 10, 98, 13, 99, 13, 10, 10, 100]
        for _ in 0..<4000 {
            let at = Int(next() % UInt64(units.count + 1))
            let length = Int(next() % UInt64(min(4, units.count - at) + 1))
            var replacement: [UInt16] = []
            for _ in 0..<Int(next() % 5) { replacement.append(alphabet[Int(next() % UInt64(alphabet.count))]) }
            var newUnits = units
            newUnits.replaceSubrange(at..<(at + length), with: replacement)
            let before = LineIndex(units: units)
            let after = before.updated(editRange: NSRange(location: at, length: length),
                                       replacementUnits: replacement, newUnits: newUnits)
            let rebuilt = LineIndex(units: newUnits)
            #expect(after == rebuilt, "edit at \(at) length \(length) seed state \(seed)")
            units = newUnits
        }
    }
}
