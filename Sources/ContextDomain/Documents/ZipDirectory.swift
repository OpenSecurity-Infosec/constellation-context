import Foundation

/// Answers "does this zip hold a file with this name?" from the zip's own
/// table of contents. Nothing is ever unpacked, and every offset, which the
/// sender of the file controls, is checked before it is used.
enum ZipDirectory {
    /// A Word file has tens of entries. This allows many thousands.
    static let largestDirectory = 4 * 1_048_576

    static func holds(_ name: String, in file: ReadOnlyFile) throws -> Bool {
        // The end record is 22 bytes plus a comment of up to 65,535.
        let tailCount = min(file.size, 22 + 65_535)
        guard tailCount >= 22 else { return false }
        let tailStart = file.size - tailCount
        let tail = [UInt8](try file.bytes(at: tailStart, count: tailCount))
        // Its comment must reach exactly to the end of the file, so an end
        // record faked inside a comment is not picked up.
        guard let end = stride(from: tailCount - 22, through: 0, by: -1).first(where: {
            tail.number($0, 4) == 0x0605_4b50 && $0 + 22 + tail.number($0 + 20, 2) == tailCount
        }) else { return false }

        let entries = tail.number(end + 10, 2)
        let length = tail.number(end + 12, 4)
        let start = tail.number(end + 16, 4)
        // Zip64 archives put 0xFFFFFFFF here, fail this check, and are "other".
        guard length <= largestDirectory, start + length <= tailStart + end else { return false }

        let directory = [UInt8](try file.bytes(at: start, count: length))
        let wanted = Array(name.utf8)
        var at = 0
        for _ in 0..<entries {
            guard at + 46 <= length, directory.number(at, 4) == 0x0201_4b50 else { return false }
            let nameLength = directory.number(at + 28, 2)
            let next = at + 46 + nameLength + directory.number(at + 30, 2) + directory.number(at + 32, 2)
            guard next <= length else { return false }
            if directory[(at + 46)..<(at + 46 + nameLength)].elementsEqual(wanted) {
                return try directory.number(at + 24, 4) > 0
                    && entryStarts(at: directory.number(at + 42, 4), named: wanted, before: start, in: file)
            }
            at = next
        }
        return false
    }

    /// The table of contents can lie, so check the entry is really there.
    private static func entryStarts(at offset: Int, named name: [UInt8], before limit: Int, in file: ReadOnlyFile) throws -> Bool {
        guard offset + 30 + name.count <= limit else { return false }
        let header = [UInt8](try file.bytes(at: offset, count: 30 + name.count))
        return header.number(0, 4) == 0x0403_4b50
            && header.number(26, 2) == name.count
            && header[30...].elementsEqual(name)
    }
}

private extension [UInt8] {
    /// Little-endian number. The caller has checked the bounds.
    func number(_ at: Int, _ count: Int) -> Int {
        (0..<count).reduce(0) { $0 | Int(self[at + $1]) << (8 * $1) }
    }
}
