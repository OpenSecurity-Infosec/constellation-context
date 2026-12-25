import Foundation
import Testing
@testable import ContextDomain

/// What makes a zip untrustworthy, checked where every reader shares it.
@Suite struct ZipDirectoryTests {
    let folder: DocumentFolder
    init() throws { folder = try DocumentFolder() }

    private func list(_ data: Data) throws -> ZipDirectory? {
        try ZipDirectory(in: ReadOnlyFile(folder.add("a.zip", data)))
    }
    /// Where each entry's line in the table of contents starts.
    private func lines(_ data: Data) -> [Int] {
        var found: [Int] = [], from = data.startIndex
        while let next = data.range(of: Data([0x50, 0x4B, 1, 2]), in: from..<data.endIndex) {
            found.append(next.lowerBound)
            from = next.upperBound
        }
        return found
    }

    @Test func unpacksAStoredEntryAndChecksIt() throws {
        // The sample zips carry no checksum, so put the right one in.
        var data = Sample.zip([("a", 100), ("b", 9)])
        var checksum = Checksum()
        checksum.add(Data(repeating: 0x20, count: 9))
        let line = lines(data)[1]
        for i in 0..<4 { data[line + 16 + i] = UInt8(truncatingIfNeeded: checksum.value >> (8 * UInt32(i))) }
        let zip = try #require(try list(data))
        let entry = try #require(try zip.entry(named: "B"))
        #expect(try zip.unpack(entry, limit: 9, meter: UnpackMeter(limit: 9)) == Array(repeating: 0x20, count: 9))
        #expect(throws: DocumentError.tooLarge(limit: 8)) { try zip.unpack(entry, limit: 8, meter: UnpackMeter(limit: 9)) }
        #expect(throws: DocumentError.tooLarge(limit: 7)) { try zip.unpack(entry, limit: 9, meter: UnpackMeter(limit: 7)) }
        let other = try #require(try zip.entry(named: "a"))
        #expect(throws: DocumentError.unreadable) { try zip.unpack(other, limit: 100, meter: UnpackMeter(limit: 100)) }
    }

    @Test func knownChecksum() {
        var checksum = Checksum()
        checksum.add(Array("123456789".utf8))
        #expect(checksum.value == 0xCBF4_3926)
    }

    @Test func aNameUsedTwiceIsRefused() throws {
        let zip = try #require(try list(Sample.zip([("word/document.xml", 5), ("Word\\Document.xml", 6), ("a", 1)])))
        #expect(throws: DocumentError.unreadable) { try zip.entry(named: "word/document.xml") }
        #expect(try zip.entry(named: "a") != nil)
        #expect(try zip.entry(named: "b") == nil)
    }

    @Test func overlapsTooManyEntriesAndZip64AreRefused() throws {
        let good = Sample.zip([("a", 50), ("b", 50)])
        #expect(try list(good) != nil)
        var overlapping = good
        // The first entry's sizes reach into the second.
        overlapping[lines(good)[0] + 20] = 60
        #expect(try list(overlapping) == nil)
        var zip64 = good
        for i in 0..<4 { zip64[lines(good)[1] + 42 + i] = 0xFF }
        #expect(try list(zip64) == nil)
        #expect(try list(Sample.zip((0..<10_000).map { ("\($0)", 0) })) != nil)
        #expect(try list(Sample.zip((0..<10_001).map { ("\($0)", 0) })) == nil)
    }
}
