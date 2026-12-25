import Foundation

extension CodeLanguage {
    /// The language of a file, or nil for plain text. The order matches
    /// `DocumentRecognizer`: the name first (so `run.sh` stays shell),
    /// then a `#!` line, then JSON seen in the first bytes. It reuses the
    /// same `named`/`shebang` rules as the recognizer.
    public static func detect(name: String, headText: String) -> CodeLanguage? {
        if let language = named(name) { return language }
        if let language = shebang(headText) { return language }
        if jsonFromHead(headText) { return .json }
        return nil
    }

    /// From the first bytes alone: a JSON text starts (after a BOM and
    /// white space) with `{` or `[`. Bare scalars are not claimed, so a
    /// plain text file holding `42` stays plain text.
    public static func jsonFromHead(_ headText: String) -> Bool {
        for unit in headText.utf16 {
            if unit == 0xFEFF || unit == 32 || unit == 9 || unit == 10 || unit == 13 { continue }
            return unit == 123 || unit == 91 // { [
        }
        return false
    }

    /// Display name for menus and status text.
    public var displayName: String {
        switch self {
        case .json: "JSON"
        case .typescript: "TypeScript"
        case .tsx: "TypeScript (TSX)"
        case .javascript: "JavaScript"
        case .swift: "Swift"
        case .python: "Python"
        case .yaml: "YAML"
        case .shell: "Shell"
        }
    }

    /// True when errors should be checked: only JSON has a checker here.
    public var checksSyntax: Bool { self == .json }
}
