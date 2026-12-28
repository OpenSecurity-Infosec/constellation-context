import AppKit
import ContextDomain

/// What is being dragged, as far as a rule knows it.
enum DropThing: Equatable {
    case photo(URL)
    /// A picture that is no file, such as one from a web page.
    case picture
    case error(String)

    /// One photo and nothing else. Several things at once, and anything that
    /// is no photo, are dropped as always. Only looks at what there is: a large
    /// picture takes a while to read, and this is on the way of the pointer.
    @MainActor
    static func photo(on board: NSPasteboard) -> DropThing? {
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if let file = files.first {
            guard files.count == 1, PhotoSource.endings.contains(file.pathExtension.lowercased()) else { return nil }
            return .photo(file)
        }
        guard let items = board.pasteboardItems, items.count == 1, items[0].availableType(from: [.png, .tiff]) != nil else { return nil }
        // Words that also come as a picture, such as cells of a spreadsheet,
        // are words. A picture from a web page has its address with it.
        if let text = items[0].string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, !isAddress(text) { return nil }
        return .picture
    }

    private static func isAddress(_ text: String) -> Bool {
        !text.contains(where: \.isWhitespace) && ["http", "https", "data", "blob", "file"].contains(URL(string: text)?.scheme?.lowercased())
    }

    /// The picture as it is on the pasteboard.
    @MainActor
    static func picture(on board: NSPasteboard) -> Data? {
        guard let item = board.pasteboardItems?.first, let type = item.availableType(from: [.png, .tiff]) else { return nil }
        return item.data(forType: type)
    }

    /// Writes a picture where the text reader can open it, as a PNG. In a
    /// folder of its own, which the caller takes away again.
    static func file(of picture: Data) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let isPNG = picture.starts(with: [0x89, 0x50, 0x4E, 0x47])
            guard let data = isPNG ? picture : NSBitmapImageRep(data: picture)?.representation(using: .png, properties: [:]) else { throw ReadPhoto.Failure.noPhoto }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("context-drop-\(UUID().uuidString)", isDirectory: true)
            let file = folder.appendingPathComponent("Photo.png")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file)
            return file
        }.value
    }

    /// Words that some program printed when it went wrong. Strict: other text
    /// dropped on a file must go in it, as always, also code that throws.
    static func error(in text: String) -> DropThing? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...8_000).contains(text.count) else { return nil }
        for line in text.split(whereSeparator: \.isNewline).prefix(40) {
            let line = String(line)
            if signs.contains(where: { $0.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil }) { return .error(text) }
        }
        return nil
    }

    private static let signs: [NSRegularExpression] = [
        // TypeError: x is not a function · Uncaught ReferenceError: … · java.lang.IllegalStateException: …
        #"^\s*(Uncaught\s+)?([a-z_$][\w$]*\.)*[A-Z][A-Za-z]*(Error|Exception)(\s*\[\w+\])?: \S"#,
        // main.swift:12:3: error: … · app.ts(12,3): error TS2345: …
        #"^\s*\S+[:(]\d+([:,]\d+)?\)?:?\s*(fatal )?error\b.*:"#,
        // error[E0382]: … · error TS2345: …
        #"^\s*error(\[\w+\]| [A-Z]+\d+): \S"#,
        #"^\s*Traceback \(most recent call last\)"#,
        // at main (app.js:12:3)
        #"^\s+at \S.*[:(]\S+:\d+:\d+\)?$"#,
        #"^\s*(fatal error|panic|npm ERR!)[: ]"#,
        #"^\s*(bash|zsh|sh): .*: (command not found|syntax error|No such file)"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }
}
