import ContextVault
import Darwin
import Foundation

/// Which paths may appear in the lookup log. The log holds vault-relative
/// paths only, and never one an AI may not see. The writer asks, and the
/// reader asks again, because a note can be made private after it was logged.
public struct LookupPath {
    public static let maxLength = 240

    private let vault: BaseVault
    private let hidden: HiddenFromAIs
    private var known: [String: Bool] = [:]

    /// Nil while nobody can say what the person hid: then nothing is logged
    /// and nothing is shown.
    public init?(vault: BaseVault) {
        guard let hidden = try? vault.hiddenFromAIs() else { return nil }
        self.vault = vault
        self.hidden = hidden
    }

    /// A vault-relative path in its plain form, or nil when it is not one:
    /// empty, absolute, with `..`, a control character, or too long.
    public static func clean(_ raw: String) -> String? {
        var parts = raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        parts.removeAll { $0 == "." }
        guard !parts.isEmpty, !raw.hasPrefix("/"), !parts.contains(".."),
              !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f })
        else { return nil }
        let path = parts.joined(separator: "/")
        return path.count <= maxLength ? path : nil
    }

    private static let binary: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "pdf", "docx", "sqlite"]
    private static let largestText = 20 * 1_048_576

    /// Whether this path may be named. True only for a file that is there, is
    /// not in a place no AI reads from, and does not call itself private.
    /// Whatever cannot be checked counts as private.
    public mutating func isVisible(_ raw: String) -> Bool {
        guard let path = Self.clean(raw) else { return false }
        if let answer = known[path] { return answer }
        let answer = check(path)
        known[path] = answer
        return answer
    }

    private func check(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        // Hidden folders, the trash and Clipboard are never read by an AI.
        guard parts.allSatisfy({ !$0.hasPrefix(".") }), parts.first?.lowercased() != "clipboard" else { return false }
        let file = vault.url(forRelativePath: path)
        guard !hidden.hides(at: file) else { return false }
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        guard CompanionRule(vault: vault).noneIsPrivate(for: file) else { return false }
        if Self.binary.contains(file.pathExtension.lowercased()) { return true }
        guard info.st_size <= Self.largestText, let data = try? Data(contentsOf: file) else { return false }
        return !hidden.hides(file, data)
    }

    /// The paths that may be named, in order.
    public mutating func visible(_ paths: [String]) -> [String] {
        paths.compactMap { Self.clean($0) }.filter { isVisible($0) }
    }
}
