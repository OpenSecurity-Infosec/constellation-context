import Foundation
import Testing
@testable import InkCore

struct BoardOrderTests {
    private func indexes(_ given: [String?]) -> [String] {
        BoardOrder.indexes(for: given.enumerated().map { (String(format: "%05d", $0), $1) })
    }

    /// What `generateNKeysBetween` in the original gives, run in Node.
    private static let made: [(String?, String?, [String])] = [
        (nil, nil, ["a0", "a1", "a2", "a3", "a4"]),
        ("az", nil, ["b00", "b01", "b02"]),
        (nil, "Z0", ["Yzx", "Yzy", "Yzz"]),
        ("zzzzzzzzzzzzzzzzzzzzzzzzzzz", nil, ["zzzzzzzzzzzzzzzzzzzzzzzzzzzV", "zzzzzzzzzzzzzzzzzzzzzzzzzzzl", "zzzzzzzzzzzzzzzzzzzzzzzzzzzt"]),
        ("b0z", "b10", ["b0zG", "b0zV"]),
        ("Zz", "a01", ["ZzG", "ZzV", "a0", "a00V"]),
        ("a0", "b00", ["a0V", "a1"]),
        ("a0zzz", "a1", ["a0zzzG", "a0zzzV", "a0zzzl"]),
        ("Yzz", "Z0V", ["YzzV", "Z0", "Z0G"]),
        ("a0", "a1", ["a0G", "a0V"]),
        ("a14G", "a14I", ["a14GG", "a14GV", "a14H", "a14HG", "a14HV"]),
        ("a1E", "a1S", ["a1G", "a1I", "a1L", "a1N", "a1P"]),
        ("a6eSAKA2D", "a6eSAKA2F", ["a6eSAKA2E"]),
        ("a6eSAM9M", "a6eSAM9O", ["a6eSAM9MV", "a6eSAM9N"]),
        ("a6eSAMM30l", "a6eSAMM32", ["a6eSAMM30p", "a6eSAMM30t", "a6eSAMM31", "a6eSAMM31V"]),
        ("a6eSAK9WUSDem", "a6eSAK9WUSDemV", ["a6eSAK9WUSDem8", "a6eSAK9WUSDemG"]),
        ("Znj", "Zo", ["Zns"]),
        ("a6eSAK9WUR83B", "a6eSAK9WUR9ia7AoV", ["a6eSAK9WUR8I", "a6eSAK9WUR8X", "a6eSAK9WUR9", "a6eSAK9WUR9B", "a6eSAK9WUR9M"]),
        ("ZoU", "ZoU8", ["ZoU1", "ZoU2", "ZoU4", "ZoU5", "ZoU6"]),
    ]

    @Test func newIndexesMatchExcalidraws() {
        for (low, high, keys) in Self.made { #expect(FractionalIndex.between(low, high, count: keys.count) == keys) }
    }

    @Test func thereIsAlwaysAnIndexBelowTheLowest() {
        #expect(FractionalIndex.between(nil, "A00000000000000000000000001", count: 1) == ["A00000000000000000000000000V"])
    }

    @Test func onlyWellFormedIndexesAreValid() {
        for good in ["a0", "Zz", "a0V", "b00", "zzzzzzzzzzzzzzzzzzzzzzzzzzz"] { #expect(FractionalIndex.isValid(good)) }
        for bad in ["", "a", "a00", "b0", "0a", "a!", "é0", "a0V0", "A" + String(repeating: "0", count: 26), "a0" + String(repeating: "V", count: 300)] {
            #expect(!FractionalIndex.isValid(bad), "\(bad)")
        }
    }

    @Test func repairKeepsWhatItCan() {
        #expect(indexes([nil, nil, nil]) == ["a0", "a1", "a2"])
        #expect(indexes(["a1", "a0"]) == ["Zz", "a0"])
        #expect(indexes(["a0", nil, "a1"]) == ["a0", "a0V", "a1"])
        // The first shape was moved to the top, and the last one to the bottom.
        #expect(indexes(["a1", "a2", "a3", "a0"]) == ["a1", "a2", "a3", "a4"])
        #expect(indexes(["a3", "a0", "a1", "a2"]) == ["Zz", "a0", "a1", "a2"])
        #expect(indexes(["a0", "a0", "a0"]) == ["a0", "a0", "a0"])
        #expect(indexes(["a0", nil, "a0", "a1"]) == ["a0", "a0G", "a0V", "a1"])
    }

    @Test func repairAlwaysGivesAnOrderAndThenChangesNothing() {
        let pool: [String?] = [nil, "", "a0", "a1", "a1V", "a2", "Zz", "b00", "x", "zzzzzzzzzzzzzzzzzzzzzzzzzzz", "A00000000000000000000000001"]
        for seed in 1...500 {
            var random = SeededGenerator(state: UInt64(seed))
            let given = (0..<Int.random(in: 0...30, using: &random)).map { _ in pool.randomElement(using: &random) ?? nil }
            let result = indexes(given)
            #expect(result.allSatisfy(FractionalIndex.isValid), "seed \(seed)")
            #expect(zip(result, result.dropFirst()).allSatisfy { !ExactText.precedes($1, $0) }, "seed \(seed)")
            #expect(indexes(result) == result, "seed \(seed)")
        }
    }

    @Test func movingAShapeUpdatesOnlyItsIndex() throws {
        var file = try BoardFile(try Fixture.named("jetbrains-hello.excalidraw").data)
        var other = try BoardFile(try Fixture.named("jetbrains-hello.excalidraw").data)
        #expect(file.updateIndexes().isEmpty)
        let last = file.board.elements.removeLast()
        file.board.elements.insert(last, at: 0)
        #expect(file.updateIndexes() == [last.id])
        file.board.elements[0].version += 1
        try other.merge(file.elements())
        #expect(other.board.elements.map(\.id) == file.board.elements.map(\.id))
    }

    @Test func aRepeatedIDGetsANumber() {
        #expect(BoardOrder.ids(for: ["a", "a-2", "a", "a", nil, "", "b"]) == ["a", "a-2", "a-3", "a-4", "shape-2", "shape-3", "b"])
    }
}
