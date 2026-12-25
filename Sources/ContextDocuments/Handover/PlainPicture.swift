import Foundation

/// Takes everything but the picture out of a PNG, JPEG, GIF or WebP without
/// touching a pixel: place, camera, owner, comments, thumbnails, and anything
/// stuck on after the end. It keeps what it knows and drops the rest, so a
/// kind of metadata nobody thought of can't slip through.
enum PlainPicture: Equatable {
    /// Safe to send as it is.
    case clean(Data)
    /// It has something that can't be cut out without changing how the
    /// picture looks. Draw it again instead.
    case redraw
    /// Cut short, or not what it says it is.
    case damaged

    static func png(_ data: Data) -> PlainPicture {
        let bytes = [UInt8](data)
        let keep: Set = ["IHDR", "PLTE", "tRNS", "gAMA", "cHRM", "sRGB", "sBIT", "IDAT", "IEND"]
        var out = Data(bytes.prefix(8))
        var at = 8
        while at + 12 <= bytes.count {
            let length = bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }
            guard length <= bytes.count - at - 12 else { return .damaged }
            let name = String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self)
            let end = at + 12 + length
            // A colour profile changes the look, and its name can be the
            // name of someone's screen.
            if name == "iCCP" || name == "cICP" { return .redraw }
            if keep.contains(name) { out.append(contentsOf: bytes[at..<end]) }
            if name == "IEND" { return .clean(out) }
            at = end
        }
        return .damaged
    }

    static func jpeg(_ data: Data) -> PlainPicture {
        let bytes = [UInt8](data)
        var out = Data([0xFF, 0xD8])
        var at = 2
        while at + 1 < bytes.count {
            guard bytes[at] == 0xFF else { return .redraw }
            let marker = bytes[at + 1]
            if marker == 0xFF { at += 1; continue }
            if marker == 0xD9 {
                out.append(contentsOf: [0xFF, 0xD9])
                return .clean(out)
            }
            guard at + 3 < bytes.count else { return .damaged }
            let length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            var end = at + 2 + length
            guard length >= 2, end <= bytes.count else { return .damaged }
            let body = bytes[(at + 4)..<end]
            switch marker {
            case 0xE0:
                // Longer than 16 holds a small copy of the picture.
                if length == 16, body.starts(with: Array("JFIF\0".utf8)) { out.append(contentsOf: bytes[at..<end]) }
            case 0xE2 where body.starts(with: Array("ICC_PROFILE\0".utf8)): return .redraw
            case 0xEE:
                // Says how the colours are stored. Without it they come out wrong.
                if length == 14, body.starts(with: Array("Adobe".utf8)) { out.append(contentsOf: bytes[at..<end]) }
            case 0xC0...0xCF, 0xDB, 0xDC, 0xDD: out.append(contentsOf: bytes[at..<end])
            case 0xDA:
                // Picture data runs until a marker that isn't padding or a restart.
                while end + 1 < bytes.count,
                      bytes[end] != 0xFF || bytes[end + 1] == 0 || (0xD0...0xD7).contains(bytes[end + 1]) { end += 1 }
                guard end + 1 < bytes.count else { return .damaged }
                out.append(contentsOf: bytes[at..<end])
            default: break
            }
            at = end
        }
        return .damaged
    }

    /// GIFs are small and rarely carry anything, so one that does is redrawn.
    static func gif(_ data: Data) -> PlainPicture {
        let bytes = [UInt8](data)
        guard bytes.count > 13 else { return .damaged }
        func table(_ flags: UInt8) -> Int { flags & 0x80 == 0 ? 0 : 3 << (Int(flags & 7) + 1) }
        /// The end of a run of blocks, each led by its length, or nil.
        func skip(_ start: Int) -> Int? {
            var at = start
            while at < bytes.count {
                if bytes[at] == 0 { return at + 1 }
                at += 1 + Int(bytes[at])
            }
            return nil
        }
        var at = 13 + table(bytes[10])
        while at < bytes.count {
            switch bytes[at] {
            case 0x3B: return at + 1 == bytes.count ? .clean(data) : .clean(Data(bytes[...at]))
            case 0x2C:
                guard at + 9 < bytes.count, let end = skip(at + 11 + table(bytes[at + 9])) else { return .damaged }
                at = end
            case 0x21:
                guard at + 2 < bytes.count, let end = skip(at + 2) else { return .damaged }
                let isTiming = bytes[at + 1] == 0xF9 && end - at == 8
                let isLoop = bytes[at + 1] == 0xFF && end - at == 19 && bytes[(at + 3)...].starts(with: Array("NETSCAPE2.0".utf8))
                guard isTiming || isLoop else { return .redraw }
                at = end
            default: return .redraw
            }
        }
        return .damaged
    }

    /// Only the simple form has no room for metadata.
    static func webp(_ data: Data) -> PlainPicture {
        let bytes = [UInt8](data)
        func number(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        guard bytes.count >= 20, number(4) + 8 <= bytes.count else { return .damaged }
        let name = String(decoding: bytes[12..<16], as: UTF8.self)
        let end = 20 + number(16) + number(16) % 2
        guard name == "VP8 " || name == "VP8L", number(4) + 8 == end else { return .redraw }
        return end == bytes.count ? .clean(data) : .clean(Data(bytes[..<end]))
    }

    /// HEIC is always redrawn. ImageIO draws half a file without a word, so
    /// check that its boxes are all there.
    static func heic(_ data: Data) -> PlainPicture {
        var at = 0
        while at < data.count {
            guard at + 8 <= data.count else { return .damaged }
            func number(_ from: Int, _ count: Int) -> UInt64 {
                (0..<count).reduce(0) { $0 << 8 | UInt64(data[data.startIndex + from + $1]) }
            }
            var length = number(at, 4)
            if length == 0 { return .redraw }
            if length == 1 {
                guard at + 16 <= data.count else { return .damaged }
                length = number(at + 8, 8)
            }
            guard length >= 8, length <= UInt64(data.count - at) else { return .damaged }
            at += Int(length)
        }
        return .redraw
    }
}
