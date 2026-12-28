import CryptoKit
import Foundation

public enum SkillCopyError: Error, Equatable, Sendable {
    case badName
    case missing
    /// A link inside a skill could point anywhere, so a skill with one is not copied.
    case containsLink
    case tooBig
    case unreadable
    /// The skill, or a file in it, is private or hidden from AIs.
    case hiddenFromAIs
    /// A skill brought in from outside holds scripts that Matt has not approved.
    case scriptsNeedApproval([String])
    /// The other app's copy is not one Context may replace.
    case wouldOverwrite(CopyState)
    case changedMeanwhile
    case unknownTarget(String)
    /// The app is switched off: nothing goes there.
    case targetOff(String)
    /// Neither readable text nor a known picture or document type, so it cannot be checked.
    case unknownFile(String)
    case writeFailed
}

/// A skill folder read once into memory. What is fingerprinted, checked for
/// privacy and written is this one reading, so nothing changes in between.
public struct SkillSnapshot: Sendable, Equatable {
    public struct Limits: Sendable, Equatable {
        public var maxFiles = 500
        public var maxFileBytes = 5_000_000
        public var maxTotalBytes = 20_000_000
        public init() {}
    }

    public struct File: Sendable, Equatable {
        /// Relative to the skill folder, with `/`.
        public var path: String
        public var data: Data
        public var executable: Bool
    }

    public var files: [File]
    public let fingerprint: String

    init(files: [File]) {
        self.files = files.sorted { $0.path < $1.path }
        var hash = SHA256()
        for file in self.files {
            hash.update(data: Data(file.path.utf8))
            hash.update(data: Data([0, file.executable ? 1 : 0]))
            var length = UInt64(file.data.count).bigEndian
            hash.update(data: Data(bytes: &length, count: 8))
            hash.update(data: file.data)
        }
        fingerprint = hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Reads a folder. Links, too many files and too many bytes are refused,
    /// never cut short. `.DS_Store` is left out.
    public static func read(_ folder: URL, limits: Limits = Limits()) throws -> SkillSnapshot {
        let fm = FileManager.default
        guard let top = try? fm.attributesOfItem(atPath: folder.path) else { throw SkillCopyError.missing }
        if top[.type] as? FileAttributeType == .typeSymbolicLink { throw SkillCopyError.containsLink }
        guard top[.type] as? FileAttributeType == .typeDirectory else { throw SkillCopyError.unreadable }
        var files: [File] = []
        var total = 0
        func walk(_ directory: URL, _ prefix: String) throws {
            guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { throw SkillCopyError.unreadable }
            for name in names.sorted() where name != ".DS_Store" {
                let url = directory.appendingPathComponent(name)
                guard let attributes = try? fm.attributesOfItem(atPath: url.path) else { throw SkillCopyError.unreadable }
                let path = prefix + name
                switch attributes[.type] as? FileAttributeType {
                case .typeSymbolicLink: throw SkillCopyError.containsLink
                case .typeDirectory: try walk(url, path + "/")
                case .typeRegular:
                    let size = (attributes[.size] as? NSNumber)?.intValue ?? Int.max
                    guard files.count < limits.maxFiles, size <= limits.maxFileBytes, total + size <= limits.maxTotalBytes else {
                        throw SkillCopyError.tooBig
                    }
                    guard let data = try? Data(contentsOf: url), data.count <= limits.maxFileBytes else { throw SkillCopyError.unreadable }
                    total += data.count
                    let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
                    files.append(File(path: path, data: data, executable: mode & 0o111 != 0))
                default: throw SkillCopyError.unreadable
                }
            }
        }
        try walk(folder, "")
        return SkillSnapshot(files: files)
    }

    private static let scriptExtensions: Set<String> = [
        "sh", "bash", "zsh", "fish", "command", "py", "rb", "js", "mjs", "cjs", "ts", "pl", "php", "ps1", "swift", "lua",
    ]

    /// Files that could run: under `scripts/`, with a script extension,
    /// marked executable, or starting with `#!`. Context never runs any of them.
    public var scripts: [String] {
        files.filter { file in
            file.path.hasPrefix("scripts/") || file.executable || file.data.starts(with: [0x23, 0x21])
                || Self.scriptExtensions.contains((file.path as NSString).pathExtension.lowercased())
        }.map(\.path)
    }

    /// Paths that differ from `other`, for "Show me".
    public func differences(from other: SkillSnapshot) -> [String] {
        let mine = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        let theirs = Dictionary(uniqueKeysWithValues: other.files.map { ($0.path, $0) })
        return Set(mine.keys).union(theirs.keys).filter { mine[$0] != theirs[$0] }.sorted()
    }

    /// Every file that decodes as UTF-8 is checked for privacy, whatever its
    /// extension. Anything else must be a known picture or document type;
    /// otherwise it cannot be checked, and the skill is refused (fail closed).
    func checkable() throws -> [File] {
        var text: [File] = []
        for file in files {
            if String(data: file.data, encoding: .utf8) != nil { text.append(file); continue }
            guard Self.binaryExtensions.contains((file.path as NSString).pathExtension.lowercased()) else {
                throw SkillCopyError.unknownFile(file.path)
            }
        }
        return text
    }

    /// Word's, Excel's and PowerPoint's are templates a skill often comes with.
    /// Those with macros in them (`docm`) are not here.
    private static let binaryExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "ico", "pdf", "docx", "xlsx", "pptx"]

    /// A fingerprint of the scripts alone (their paths, marks and bytes). A yes
    /// to scripts is a yes to exactly this, and ends when a script changes.
    public var scriptsFingerprint: String {
        let names = Set(scripts)
        return SkillSnapshot(files: files.filter { names.contains($0.path) }).fingerprint
    }
}

/// A skill name is one folder name in the other app, nothing more.
public func isSafeSkillName(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= 128 && !name.hasPrefix(".")
        && !name.contains(where: { $0 == "/" || $0 == "\\" || $0 == "\0" || $0 == ":" || $0.isNewline })
}
