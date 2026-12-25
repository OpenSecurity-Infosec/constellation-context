import Compression
import Foundation

/// A zip's own table of contents, and the only code that unpacks an entry.
/// The recognizer and the Word reader both use it, so they can't disagree
/// about what is in a file. Every offset and size, which the sender of the
/// file controls, is checked before it is used.
package struct ZipDirectory {
    package struct Entry {
        let name: [UInt8]
        let flags: Int
        let method: Int
        let checksum: UInt32
        let packedSize: Int
        package let size: Int
        let offset: Int
        /// Where the next entry, or the table of contents, begins.
        var end = 0
    }

    /// A Word file has tens of entries. This allows many thousands.
    static let largestDirectory = 4 * 1_048_576
    static let maximumEntries = 10_000
    /// `_rels/.rels` has about four lines.
    static let largestPackageRelationships = 65_536

    private let file: ReadOnlyFile
    private let entries: [String: Entry]
    private let repeated: Set<String>

    /// Nil when the table of contents is damaged, lies, or is zip64.
    init?(in file: ReadOnlyFile) throws {
        // The end record is 22 bytes plus a comment of up to 65,535.
        let tailCount = min(file.size, 22 + 65_535)
        guard tailCount >= 22 else { return nil }
        let tailStart = file.size - tailCount
        let tail = [UInt8](try file.bytes(at: tailStart, count: tailCount))
        // Its comment must reach exactly to the end of the file, so an end
        // record faked inside a comment is not picked up.
        guard let end = stride(from: tailCount - 22, through: 0, by: -1).first(where: {
            tail.number($0, 4) == 0x0605_4b50 && $0 + 22 + tail.number($0 + 20, 2) == tailCount
        }) else { return nil }

        let count = tail.number(end + 10, 2)
        let length = tail.number(end + 12, 4)
        let start = tail.number(end + 16, 4)
        // Zip64 archives put the largest number here and fail these checks.
        guard count <= Self.maximumEntries, length <= Self.largestDirectory,
              start + length <= tailStart + end else { return nil }

        let table = [UInt8](try file.bytes(at: start, count: length))
        var list: [Entry] = []
        var at = 0
        for _ in 0..<count {
            guard at + 46 <= length, table.number(at, 4) == 0x0201_4b50 else { return nil }
            let nameEnd = at + 46 + table.number(at + 28, 2)
            let next = nameEnd + table.number(at + 30, 2) + table.number(at + 32, 2)
            guard next <= length, table.number(at + 34, 2) == 0 else { return nil }
            list.append(Entry(
                name: Array(table[(at + 46)..<nameEnd]), flags: table.number(at + 8, 2),
                method: table.number(at + 10, 2), checksum: UInt32(table.number(at + 16, 4)),
                packedSize: table.number(at + 20, 4), size: table.number(at + 24, 4),
                offset: table.number(at + 42, 4)))
            at = next
        }
        guard at == length else { return nil }

        // Entries that share bytes are how a small file unpacks to a huge one.
        list.sort { $0.offset < $1.offset }
        for i in list.indices {
            list[i].end = i + 1 < list.count ? list[i + 1].offset : start
            guard list[i].offset + 30 + list[i].name.count + list[i].packedSize <= list[i].end else { return nil }
        }

        var entries: [String: Entry] = [:]
        var repeated: Set<String> = []
        for entry in list {
            let key = Self.key(String(decoding: entry.name, as: UTF8.self))
            if entries.updateValue(entry, forKey: key) != nil { repeated.insert(key) }
        }
        self.file = file
        self.entries = entries
        self.repeated = repeated
    }

    /// The same version of the file that was recognised and hashed.
    package init(of document: DocumentFile) throws {
        let file: ReadOnlyFile
        do { file = try ReadOnlyFile(document.url) } catch DocumentError.unreadable {
            throw DocumentError.unreadable
        } catch { throw DocumentError.changedWhileReading }
        guard file.version == document.version else { throw DocumentError.changedWhileReading }
        guard let directory = try ZipDirectory(in: file) else { throw DocumentError.unreadable }
        self = directory
    }

    /// Part names are the same whatever their case (the Open Packaging rule).
    static func key(_ name: String) -> String {
        let path = name.replacingOccurrences(of: "\\", with: "/")
        return (path.hasPrefix("/") ? String(path.dropFirst()) : path).lowercased()
    }

    /// Throws when two entries have the name: apps differ on which one counts.
    package func entry(named name: String) throws -> Entry? {
        let key = Self.key(name)
        guard !repeated.contains(key) else { throw DocumentError.unreadable }
        return entries[key]
    }

    /// Whether this is the main part of an Office file: there, not empty, and
    /// the one the package names. Unpacks `_rels/.rels` and nothing else.
    static func holds(_ name: String, in file: ReadOnlyFile) throws -> Bool {
        guard let zip = try ZipDirectory(in: file) else { return false }
        do {
            guard let entry = try zip.entry(named: name), entry.size > 0 else { return false }
            _ = try zip.start(of: entry)
            return try zip.mainPart(UnpackMeter(limit: largestPackageRelationships)) == key(name)
        } catch DocumentError.unreadable { return false } catch DocumentError.tooLarge { return false }
    }

    /// Where the entry's own bytes begin. The table of contents can lie, so
    /// this checks that the entry is really there.
    private func start(of entry: Entry) throws -> Int {
        let header = [UInt8](try file.bytes(at: entry.offset, count: 30 + entry.name.count))
        let start = entry.offset + header.count + header.number(28, 2)
        guard header.number(0, 4) == 0x0403_4b50, header.number(8, 2) == entry.method,
              header.number(26, 2) == entry.name.count, header[30...].elementsEqual(entry.name),
              start + entry.packedSize <= entry.end
        else { throw DocumentError.unreadable }
        return start
    }

    /// Unpacks one entry a piece at a time. Stops as soon as it passes
    /// `limit` or the meter's total, whatever sizes the file states.
    package func unpack(_ entry: Entry, limit: Int, meter: UnpackMeter) throws -> [UInt8] {
        // Bit 0 is a password. Other methods are refused, never guessed at.
        guard entry.flags & 1 == 0, entry.method == 0 || entry.method == 8 else { throw DocumentError.unreadable }
        guard entry.size <= limit else { throw DocumentError.tooLarge(limit: limit) }
        var at = try start(of: entry)
        let packedEnd = at + entry.packedSize
        var output: [UInt8] = []
        output.reserveCapacity(entry.size)
        var checksum = Checksum()

        func take(_ piece: some Collection<UInt8>) throws {
            guard output.count + piece.count <= limit else { throw DocumentError.tooLarge(limit: limit) }
            try meter.add(piece.count)
            output.append(contentsOf: piece)
            checksum.add(piece)
        }
        func nextPacked() throws -> [UInt8] {
            let piece = [UInt8](try file.bytes(at: at, count: min(UnpackMeter.pieceSize, packedEnd - at)))
            at += piece.count
            return piece
        }

        if entry.method == 0 {
            while at < packedEnd { try take(nextPacked()) }
        } else if entry.packedSize > 0 {
            // Raw DEFLATE is what this framework calls zlib.
            let room = UnsafeMutablePointer<UInt8>.allocate(capacity: UnpackMeter.pieceSize)
            defer { room.deallocate() }
            var stream = compression_stream(dst_ptr: room, dst_size: 0, src_ptr: UnsafePointer(room), src_size: 0, state: nil)
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
            else { throw DocumentError.unreadable }
            defer { compression_stream_destroy(&stream) }
            var finished = false
            while !finished {
                guard at < packedEnd else { throw DocumentError.unreadable }
                let packed = try nextPacked()
                try packed.withUnsafeBufferPointer { source in
                    guard let base = source.baseAddress else { throw DocumentError.unreadable }
                    stream.src_ptr = base
                    stream.src_size = source.count
                    let flags = at == packedEnd ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    while !finished {
                        let before = stream.src_size
                        stream.dst_ptr = room
                        stream.dst_size = UnpackMeter.pieceSize
                        let status = compression_stream_process(&stream, flags)
                        let made = UnpackMeter.pieceSize - stream.dst_size
                        try take(UnsafeBufferPointer(start: room, count: made))
                        if status == COMPRESSION_STATUS_END {
                            finished = true
                        } else if status != COMPRESSION_STATUS_OK {
                            throw DocumentError.unreadable
                        } else if made == 0, stream.src_size == 0 || stream.src_size == before {
                            // It wants more. At the end there is none.
                            guard flags == 0, stream.src_size == 0 else { throw DocumentError.unreadable }
                            break
                        }
                    }
                }
            }
            guard stream.src_size == 0, at == packedEnd else { throw DocumentError.unreadable }
        }
        guard output.count == entry.size, checksum.value == entry.checksum else { throw DocumentError.unreadable }
        return output
    }
}

/// Counts every byte unpacked from one file, over all its parts, and stops at
/// a total. Also where unpacking notices that it was cancelled.
package final class UnpackMeter {
    package static let pieceSize = 65_536
    private let limit: Int
    private let afterPiece: (Int) -> Void
    package private(set) var unpacked = 0

    package init(limit: Int, afterPiece: @escaping (Int) -> Void = { _ in }) {
        self.limit = limit
        self.afterPiece = afterPiece
    }

    func add(_ count: Int) throws {
        try Task.checkCancellation()
        unpacked += count
        guard unpacked <= limit else { throw DocumentError.tooLarge(limit: limit) }
        afterPiece(unpacked)
    }
}

/// The CRC-32 every zip entry carries.
package struct Checksum {
    private static let table: [UInt32] = (0..<256).map { byte in
        (0..<8).reduce(UInt32(byte)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }
    private var state = UInt32.max
    package var value: UInt32 { ~state }

    package init() {}

    package mutating func add(_ bytes: some Collection<UInt8>) {
        var state = state
        Self.table.withUnsafeBufferPointer { table in
            for byte in bytes { state = table[Int(UInt8(truncatingIfNeeded: state) ^ byte)] ^ (state >> 8) }
        }
        self.state = state
    }
}

private extension [UInt8] {
    /// Little-endian number. The caller has checked the bounds.
    func number(_ at: Int, _ count: Int) -> Int {
        (0..<count).reduce(0) { $0 | Int(self[at + $1]) << (8 * $1) }
    }
}
