import ContextDocuments
import ContextDomain
import ContextVault
import Darwin
import Foundation

/// Asks again, at the moment of showing, whether the AI that sent a path may
/// know the file is there. The person can have hidden it since it was sent.
///
/// The same rules as `FileGate` in ContextAutomation, which the app can't use:
/// it doesn't depend on that module. Change both together.
struct ShownFileGate: Sendable {
    let vault: BaseVault
    /// The label of the AI that sent it, for packs marked Client data.
    let agent: String?

    struct Allowed: Sendable {
        let url: URL
        /// Inside the vault, spelled as on disk.
        let path: String
        /// Nil for one too large to read, which can only be opened.
        let file: DocumentFile?
    }

    private static let largestFile = HandoverLimits().fileBytes
    private static let largestText = 20 * 1_048_576

    /// Nil for a file that is missing, private, outside the vault or anywhere
    /// AIs don't get to. Reads the file, so call it off the main thread.
    func open(_ path: String) -> Allowed? {
        guard let (url, inside) = locate(path) else { return nil }
        let rule = CompanionRule(vault: vault)
        guard rule.noneIsPrivate(for: url),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              let format = try? DocumentRecognizer.recognize(url).format else { return nil }
        let isText = Self.isText(format, name: url.lastPathComponent)
        guard size <= Self.largestText || !isText else { return nil }
        guard size <= Self.largestFile else {
            return format != .unknown && rule.isKnownPublic(url) ? Allowed(url: url, path: inside, file: nil) : nil
        }
        guard let file = try? DocumentFile(reading: url), !isText || saysItIsPublic(file) else { return nil }
        // Parts left out are left out for AIs. The person sees all of it.
        switch rule.verdict(for: url, hash: file.hash) {
        case .whole, .parts: return Allowed(url: url, path: inside, file: file)
        case .unclear, .hidden: return nil
        }
    }

    /// A named note link must designate the same file by its real vault path.
    /// Check permissions on the bytes we are about to show, even on a retry.
    func note(_ path: String) -> URL? {
        guard NotePath.isSafe(path), let (url, inside) = locate(path), inside == path,
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.largestText,
              let data = try? Data(contentsOf: url), saysItIsPublic(data) else { return nil }
        switch CompanionRule(vault: vault).verdict(for: url, bytes: data) {
        case .whole, .parts: return url
        case .unclear, .hidden: return nil
        }
    }

    private func locate(_ path: String) -> (url: URL, path: String)? {
        guard ShowRequest.isSafe(path),
              let root = Self.realPath(vault.root.path), let real = Self.realPath(vault.root.path + "/" + path) else { return nil }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard real.hasPrefix(prefix) else { return nil }
        let inside = String(real.dropFirst(prefix.count))
        let folders = inside.split(separator: "/")
        guard !folders.contains(where: { $0.hasPrefix(".") }), folders.first?.lowercased() != "clipboard",
              let hidden = try? vault.hiddenFromAIs(), !hidden.hides(at: vault.url(forRelativePath: path)),
              !hidden.hides(at: URL(fileURLWithPath: real)) else { return nil }
        var info = stat()
        guard lstat(real, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return (URL(fileURLWithPath: real), inside)
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        let real = String(cString: resolved)
        return (try? URL(fileURLWithPath: real).resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? real
    }

    private static func isText(_ format: DocumentFormat, name: String) -> Bool {
        if ["md", "markdown"].contains((name as NSString).pathExtension.lowercased()) { return true }
        return switch format {
        case .markdown, .plainText, .sourceCode, .csv, .tsv, .excalidraw, .excalidrawMarkdown: true
        case .png, .jpeg, .gif, .webp, .heic, .tiff, .pdf, .docx, .sqlite, .unknown: false
        }
    }

    private func saysItIsPublic(_ file: DocumentFile) -> Bool {
        guard let data = try? file.data(limit: Self.largestText) else { return false }
        return saysItIsPublic(data)
    }

    private func saysItIsPublic(_ data: Data) -> Bool {
        guard let hidden = try? vault.hiddenFromAIs(), !hidden.hides(data: data),
              let text = Self.decode(data), !Companion.isCompanion(text) else { return false }
        guard let pack = PackManifest(parsing: text), pack.clientData else { return true }
        return pack.lists(agent)
    }

    static func decode(_ data: Data) -> String? {
        String(validating: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, as: UTF8.self)
    }
}
