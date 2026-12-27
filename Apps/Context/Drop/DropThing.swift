import AppKit
import ContextDomain

/// What is being dragged, as far as a rule knows it.
enum DropThing: Equatable {
    /// `isCopy`: it came as a picture and not as a file, and was written to a
    /// place of its own, which goes when the drop is over.
    case photo(URL, isCopy: Bool)
    case error(String)

    var kind: DropRule.Thing {
        switch self {
        case .photo: .photo
        case .error: .error
        }
    }

    /// One photo and nothing else. Several things at once, and anything that
    /// is no photo, are dropped as always.
    @MainActor
    static func photo(on board: NSPasteboard) -> DropThing? {
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if let file = files.first {
            guard files.count == 1, PhotoSource.endings.contains(file.pathExtension.lowercased()) else { return nil }
            return .photo(file, isCopy: false)
        }
        guard board.pasteboardItems?.count == 1, let data = png(on: board) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("context-drop-\(UUID().uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent("Photo.png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file)
        } catch { return nil }
        return .photo(file, isCopy: true)
    }

    private static func png(on board: NSPasteboard) -> Data? {
        if let data = board.data(forType: .png) { return data }
        return board.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
    }

    /// Takes the copy away again.
    func clean() {
        guard case .photo(let url, isCopy: true) = self else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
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
