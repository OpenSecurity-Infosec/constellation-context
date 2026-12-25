import ContextDomain
import Foundation
import Testing

/// Opt-in: CONTEXT_CODE_FOLDER=/some/checkout swift test --filter CodeRealFilesTests
///
/// Colors every code file under the folder. A line added at the end of a whole
/// file must not be inside a text or comment.
@Suite struct CodeRealFilesTests {
    static let folder = ProcessInfo.processInfo.environment["CONTEXT_CODE_FOLDER"]
    static let kinds: [String: CodeLanguage] = [
        "js": .javascript, "mjs": .javascript, "ts": .typescript, "tsx": .tsx, "swift": .swift,
        "py": .python, "yml": .yaml, "yaml": .yaml, "sh": .shell,
    ]

    @Test(.enabled(if: folder != nil)) func noFileEndsInsideATextOrComment() {
        guard let folder = Self.folder, let files = FileManager.default.enumerator(atPath: folder) else { return }
        var counts: [CodeLanguage: Int] = [:]
        for case let name as String in files {
            guard let language = Self.kinds[(name as NSString).pathExtension],
                  let text = try? String(contentsOfFile: folder + "/" + name, encoding: .utf8) else { continue }
            counts[language, default: 0] += 1
            let last = allTokens(text + (language == .yaml ? "\nzz: 1" : "\n;return"), language).last { $0.range.length > 1 }
            #expect(last?.kind == (language == .yaml ? .key : .keyword), "\(name)")
        }
        print("Files read:", counts)
    }
}
