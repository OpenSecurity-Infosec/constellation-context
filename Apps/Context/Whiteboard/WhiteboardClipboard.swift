import AppKit

/// Finds Excalidraw's shapes on a pasteboard. Excalidraw writes them as text,
/// and newer versions also under a type of their own. No browser gives a page's
/// own types a name on the Mac: each packs them into one item in its own way.
enum WhiteboardClipboard {
    static let shapes = NSPasteboard.PasteboardType("com.excalidraw.json")
    /// What Excalidraw calls its shapes, now and before.
    private static let names = [
        "application/vnd.excalidraw.clipboard+json", "application/vnd.excalidraw+json", "excalidraw/clipboard",
        "excalidraw-api/clipboard",
    ]
    static let chromium = NSPasteboard.PasteboardType("org.chromium.web-custom-data")
    static let webKit = NSPasteboard.PasteboardType("com.apple.WebKit.custom-pasteboard-data")
    static let firefox = NSPasteboard.PasteboardType("org.mozilla.custom-clipdata")
    static let webFormats = NSPasteboard.PasteboardType("org.w3.web-custom-format.map")

    /// Every type that could hold shapes, for the Edit menu.
    static let types = [shapes] + names.map { NSPasteboard.PasteboardType($0) } + [chromium, webKit, firefox, webFormats, .string]

    /// What may be shapes, the surest first.
    static func candidates(on pasteboard: NSPasteboard) -> [Data] {
        var found = ([shapes] + names.map { NSPasteboard.PasteboardType($0) }).compactMap { pasteboard.data(forType: $0) }
        for (type, read) in [(chromium, fromChromium), (webKit, fromWebKit), (firefox, fromFirefox)] {
            guard let packed = pasteboard.data(forType: type).flatMap(read) else { continue }
            found += names.compactMap { packed[$0].map { Data($0.utf8) } }
        }
        // `navigator.clipboard.write` with a "web " type.
        if let map = pasteboard.data(forType: webFormats).flatMap({ try? JSONDecoder().decode([String: String].self, from: $0) }) {
            found += names.compactMap { map[$0].flatMap { pasteboard.data(forType: NSPasteboard.PasteboardType($0)) } }
        }
        if let text = pasteboard.string(forType: .string), text.contains("\"excalidraw") { found.append(Data(text.utf8)) }
        return found
    }

    // MARK: - How the browsers pack them

    /// Reads from bytes that anybody may have written; nothing past the end.
    private struct Reader {
        var bytes: ArraySlice<UInt8>

        init(_ data: Data) { bytes = [UInt8](data)[...] }

        mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
            guard count >= 0, count <= bytes.count else { return nil }
            defer { bytes = bytes.dropFirst(count) }
            return bytes.prefix(count)
        }

        /// A whole number in 4 or 8 bytes, the lowest byte first.
        mutating func number(_ size: Int = 4) -> Int? {
            take(size).flatMap { Int(exactly: $0.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }) }
        }

        mutating func bigEndian() -> Int? { take(4).map { $0.reduce(0) { $0 << 8 | Int($1) } } }

        mutating func text(bytes count: Int) -> String? {
            take(count).flatMap { String(bytes: $0, encoding: .utf16LittleEndian) }
        }
    }

    /// Chromium's `WriteCustomDataToPickle`, so Chrome, Edge and the apps built
    /// on Electron.
    private static func fromChromium(_ data: Data) -> [String: String]? {
        var reader = Reader(data)
        guard reader.number() != nil, let count = reader.number() else { return nil }
        func text() -> String? {
            guard let length = reader.number(), let text = reader.text(bytes: length * 2) else { return nil }
            // Everything starts at a multiple of 4.
            if length % 2 == 1 { _ = reader.take(2) }
            return text
        }
        var result: [String: String] = [:]
        for _ in 0..<count {
            guard let type = text(), let value = text() else { break }
            result[type] = value
        }
        return result
    }

    /// WebKit's `PasteboardCustomData`, so Safari.
    private static func fromWebKit(_ data: Data) -> [String: String]? {
        var reader = Reader(data)
        func text() -> String? {
            guard let length = reader.number() else { return nil }
            if length == Int(UInt32.max) { return "" }
            guard let isNarrow = reader.take(1)?.first else { return nil }
            return isNarrow == 1
                ? reader.take(length).flatMap { String(bytes: $0, encoding: .isoLatin1) }
                : reader.text(bytes: length * 2)
        }
        guard reader.number() == 1, text() != nil, let count = reader.number(8) else { return nil }
        var result: [String: String] = [:]
        for _ in 0..<count {
            guard let type = text(), let value = text() else { break }
            result[type] = value
        }
        return result
    }

    /// Firefox's `application/x-moz-custom-clipdata`.
    private static func fromFirefox(_ data: Data) -> [String: String]? {
        var reader = Reader(data)
        var result: [String: String] = [:]
        while reader.bigEndian() == 1 {
            guard let first = reader.bigEndian(), let type = reader.text(bytes: first),
                  let second = reader.bigEndian(), let value = reader.text(bytes: second) else { break }
            result[type] = value
        }
        return result
    }
}
