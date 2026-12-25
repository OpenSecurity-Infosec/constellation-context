import Darwin
import Foundation
import os

/// What no AI may see: whatever is `#private`, and the tags and folders the
/// person listed under "No AI ever sees". For an AI a file that this hides is
/// not there.
///
/// It is the answer for one moment. Get a new one for each question, with
/// `BaseVault.hiddenFromAIs()`.
///
/// - A tag counts in every place where `#private` does (`NotePrivacy`).
/// - A folder counts with all that is in it, however the file is asked for: by
///   where the file really is, and by the way that was taken. Folders are
///   compared by their number on the disk, so letter case, accents and links
///   are the file system's own business.
/// - The list only ever adds. Nothing in it makes a `#private` note visible.
public struct HiddenFromAIs: Equatable, Sendable {
    /// One line of the list, as it is stored in the settings.
    public enum Entry: Hashable, Sendable {
        /// `#client`, without the `#`.
        case tag(String)
        /// `Clients/Acme/`, seen from the vault. The slash at the end tells it
        /// from a tag. One that begins with `#` is stored as `./#name/`.
        case folder(String)

        /// Nil when nobody can say what is meant, such as `client`.
        public init?(_ stored: String) {
            let text = stored.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("#") {
                var name = text.dropFirst()
                for ending in ["/*", "/…", "/"] where name.hasSuffix(ending) { name = name.dropLast(ending.count) }
                guard !name.isEmpty, !name.contains(where: { $0.isWhitespace || "#,\"".contains($0) }) else { return nil }
                self = .tag(String(name))
            } else {
                guard text.hasSuffix("/"), !text.hasPrefix("/"), !text.contains("\0") else { return nil }
                let parts = text.split(separator: "/").filter { $0 != "." }
                guard !parts.contains("..") else { return nil }
                self = .folder(parts.joined(separator: "/"))
            }
        }

        /// For a folder the person chose. Nil for one that isn't in the vault,
        /// for the vault itself, and for one whose name begins with a dot,
        /// which AIs never get into.
        public init?(folder: URL, in vault: BaseVault) {
            func spelled(_ url: URL) -> String? {
                (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath
            }
            guard let root = spelled(vault.root), let path = spelled(folder), path.hasPrefix(root + "/"), HiddenFromAIs.FolderID(path) != nil else { return nil }
            let inside = String(path.dropFirst(root.count + 1))
            guard !inside.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
            self = .folder(inside)
        }

        /// False for a folder that has another name now, or is gone.
        public func isThere(in vault: BaseVault) -> Bool {
            guard case .folder(let path) = self else { return true }
            return HiddenFromAIs.folderID(path, in: vault.root) != nil
        }

        public var stored: String {
            switch self {
            case .tag(let name): "#" + name
            case .folder(let path): (path.isEmpty || path.hasPrefix("#") ? "./" : "") + (path.isEmpty ? "" : path + "/")
            }
        }

        /// Whether two lines hide the same. Two folders are only compared by
        /// their spelling here.
        public func isSame(as other: Entry) -> Bool {
            switch (self, other) {
            case (.tag(let a), .tag(let b)): HiddenTag.fold(a[...]) == HiddenTag.fold(b[...])
            case (.folder(let a), .folder(let b)): a.lowercased() == b.lowercased()
            default: false
            }
        }
    }

    /// Only `#private`.
    public static let onlyPrivate = HiddenFromAIs(tags: [], folders: [])

    private let tags: [HiddenTag]
    private let folders: Set<FolderID>

    private init(tags: [HiddenTag], folders: Set<FolderID>) { (self.tags, self.folders) = (tags, folders) }

    /// The tags of a list, without its folders.
    init(tagsOf entries: [Entry]) {
        tags = entries.reduce(into: []) { tags, entry in
            guard case .tag(let name) = entry else { return }
            let tag = HiddenTag(name)
            if tag != .private, !tags.contains(tag) { tags.append(tag) }
        }
        folders = []
    }

    /// Throws when a listed folder isn't there. It may have another name now,
    /// and then everything in it would come out.
    init(_ entries: [Entry], in root: URL) throws(HiddenListError) {
        var folders = Set<FolderID>()
        for case .folder(let path) in entries {
            guard let id = Self.folderID(path, in: root) else { throw .folderMissing(path) }
            folders.insert(id)
        }
        self.init(tags: Self(tagsOf: entries).tags, folders: folders)
    }

    static func folderID(_ path: String, in root: URL) -> FolderID? {
        FolderID(path.isEmpty ? root.path : root.path + "/" + path)
    }

    // MARK: - Asking

    public var hasTags: Bool { !tags.isEmpty }
    public var hasFolders: Bool { !folders.isEmpty }

    /// The whole question: by where the file is, and by what is in it.
    public func hides(_ file: URL, _ data: Data) -> Bool { hides(at: file) || hides(data: data) }

    /// By what it says alone. Bytes that aren't text are hidden, as in
    /// `NotePrivacy.isPrivate(data:)`.
    public func hides(data: Data) -> Bool {
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { return true }
        return hides(text: text)
    }

    public func hides(text: String) -> Bool { NotePrivacy.hides(text, tags) }

    /// Whether a tag from a note's front matter or text, with or without `#`,
    /// is one of the person's.
    public func hides(tag: String) -> Bool {
        let name = tag.hasPrefix("#") ? tag.dropFirst() : tag[...]
        return tags.contains { $0.names(name) }
    }

    /// By where it is alone: a file or folder that is, or is in, a listed
    /// folder. True as well when nobody can say where it is.
    public func hides(at file: URL) -> Bool {
        guard hasFolders else { return false }
        // `..` is taken out of the way that was asked for. The real place
        // comes from the disk and has none.
        let asked = file.standardizedFileURL.path
        guard let found = realpath(file.path, nil) else { return true }
        defer { free(found) }
        let real = String(cString: found)
        return isInside(real) || (asked != real && isInside(asked))
    }

    private func isInside(_ path: String) -> Bool {
        var path = path
        while true {
            if let id = FolderID(path), folders.contains(id) { return true }
            guard path != "/", !path.isEmpty, path != "." else { return false }
            path = (path as NSString).deletingLastPathComponent
        }
    }

    /// Tells a folder from every other, whatever it is called.
    struct FolderID: Hashable {
        let device: dev_t
        let number: ino_t

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            (device, number) = (info.st_dev, info.st_ino)
        }
    }
}

/// Why nobody knows what the person hid. No AI gets anything then.
public enum HiddenListError: Error, Equatable, Sendable {
    /// The settings are there and can't be read, or the list in them.
    case unreadable
    /// A listed folder, seen from the vault, has another name or is gone.
    case folderMissing(String)

    /// For an AI, and the same whatever the reason: it names nothing.
    public static let message = "Context can't tell which notes the person keeps from AIs, so it gives out nothing. "
        + "The person can put this right in Context, under Settings, AIs, at “No AI ever sees”."
    /// The same for the person.
    public static let messageForPerson = "Context can't tell which notes you keep from AIs, so nothing goes to an AI. "
        + "You can put this right in Settings, AIs, at “No AI ever sees”."
}

/// Where "No AI ever sees" is stored. It is read again for every question, so
/// a change counts from the next one, in the app and in `contextctl`.
public struct HiddenList: Equatable, Sendable {
    /// For a vault that has no settings, as in most tests: only `#private`.
    public static let onlyPrivate = HiddenList(settingsURL: nil) { _ in [] }

    /// What a `BaseVault` gets that isn't told. The app sets it once, before
    /// it opens anything, so no part of it can forget the person's list.
    /// Tests leave it alone.
    public static var standard: HiddenList {
        get { shared.withLock { $0 } }
        set { shared.withLock { $0 = newValue } }
    }

    private static let shared = OSAllocatedUnfairLock(initialState: onlyPrivate)

    public let settingsURL: URL?
    private let parse: @Sendable (Data) throws -> [String]
    private let last = Last()

    /// `parse` finds the list in the settings, and throws when it can't.
    public init(settingsURL: URL?, parse: @escaping @Sendable (Data) throws -> [String]) {
        (self.settingsURL, self.parse) = (settingsURL, parse)
    }

    public static func == (a: HiddenList, b: HiddenList) -> Bool { a.settingsURL == b.settingsURL }

    /// The list as it is now. Without a settings file it is empty: nobody
    /// chose anything yet.
    public func entries() throws(HiddenListError) -> [HiddenFromAIs.Entry] {
        guard let settingsURL else { return [] }
        let data: Data
        do { data = try Data(contentsOf: settingsURL) } catch {
            var info = stat()
            guard lstat(settingsURL.path, &info) != 0, errno == ENOENT else { throw .unreadable }
            return []
        }
        if let known = last.entries(for: data) { return known }
        guard let lines = try? parse(data) else { throw .unreadable }
        var entries: [HiddenFromAIs.Entry] = []
        for line in lines where !line.allSatisfy(\.isWhitespace) {
            guard let entry = HiddenFromAIs.Entry(line) else { throw .unreadable }
            entries.append(entry)
        }
        last.remember(entries, for: data)
        return entries
    }

    /// The person's tags, for joining two versions of a note. That can't wait
    /// for a damaged file, so then it is the last list that could be read.
    public func tags() -> HiddenFromAIs {
        HiddenFromAIs(tagsOf: (try? entries()) ?? last.entries ?? [])
    }

    /// Parsing the same bytes again gives the same list.
    private final class Last: Sendable {
        private let state = OSAllocatedUnfairLock<(data: Data, entries: [HiddenFromAIs.Entry])?>(initialState: nil)

        var entries: [HiddenFromAIs.Entry]? { state.withLock { $0?.entries } }
        func entries(for data: Data) -> [HiddenFromAIs.Entry]? { state.withLock { $0?.data == data ? $0?.entries : nil } }
        func remember(_ entries: [HiddenFromAIs.Entry], for data: Data) { state.withLock { $0 = (data, entries) } }
    }
}

extension BaseVault {
    /// What no AI may see in this vault, right now.
    public func hiddenFromAIs() throws(HiddenListError) -> HiddenFromAIs {
        try HiddenFromAIs(try hiddenList.entries(), in: root)
    }
}
