import ContextDomain
import ContextVault
import Foundation

/// Whether a model may be sent what is on this page. It is the app's one
/// check (`ContextWindowController.mayRead`: the words, the folder and the
/// person's own list), asked of the text as it is now. Anything unknown
/// says no: no note, no vault, a list that cannot be read.
///
/// The suggester asks several times for every key, so two things are kept:
/// the person's list, read from the disk at most once in `lifetime` seconds,
/// and the answer for the text as it is, until the text, the file or the
/// list changes. A key therefore scans the text once and reads no file.
/// `mayReadNow` keeps nothing: it is for the moment before a request leaves.
@MainActor
final class WriterPrivacy {
    struct Source {
        var text: () -> String?
        var file: () -> URL?
        var vault: () -> BaseVault?
        /// False when the page shows no note, or one that nobody knows the
        /// place of.
        var hasNote: () -> Bool
    }

    static let lifetime: TimeInterval = 0.25

    private let source: Source
    private let now: () -> Date
    private var version = 0
    /// The list as read, nil when it could not be, and when it was read.
    private var list: (hidden: HiddenFromAIs?, at: Date, generation: Int)?
    private var generation = 0
    private var cached: (version: Int, generation: Int, file: URL?, verdict: Bool)?
    /// How often the text was really checked. For tests.
    private(set) var checks = 0
    /// How often the list was really read. For tests.
    private(set) var listReads = 0

    init(_ source: Source, now: @escaping () -> Date = Date.init) {
        self.source = source
        self.now = now
    }

    /// The text changed.
    func textChanged() { version += 1 }

    func mayRead() -> Bool {
        let hidden = currentList(fresh: false)
        let file = source.file()
        if let cached, cached.version == version, cached.generation == generation, cached.file == file { return cached.verdict }
        return decide(hidden, file: file)
    }

    /// The answer now, from the text and the list as they are on the disk,
    /// whatever was kept. What is kept is brought up to date with it.
    func mayReadNow() -> Bool {
        let hidden = currentList(fresh: true)
        return decide(hidden, file: source.file())
    }

    /// The same asked of the page's file, off the main thread: another program
    /// may have made it private a moment ago, and the page doesn't show that
    /// yet. True for a page that has no file so far.
    func mayReadFile() async -> Bool {
        guard source.hasNote() else { return false }
        guard let file = source.file(), let vault = source.vault() else { return true }
        return await Task.detached(priority: .userInitiated) {
            guard FileManager.default.fileExists(atPath: file.path) else { return true }
            guard let hidden = try? vault.hiddenFromAIs(), let data = try? Data(contentsOf: file) else { return false }
            return !hidden.hides(file, data) && PackManifest.mayOpen(String(decoding: data, as: UTF8.self), ai: nil)
        }.value
    }

    private func currentList(fresh: Bool) -> HiddenFromAIs? {
        if !fresh, let list, now().timeIntervalSince(list.at) < Self.lifetime { return list.hidden }
        listReads += 1
        generation += 1
        var hidden: HiddenFromAIs?
        if let vault = source.vault() { hidden = try? vault.hiddenFromAIs() }
        list = (hidden, now(), generation)
        return hidden
    }

    private func decide(_ hidden: HiddenFromAIs?, file: URL?) -> Bool {
        checks += 1
        var verdict = false
        if source.hasNote(), let text = source.text(), let hidden {
            verdict = ContextWindowController.mayRead(text, of: file, hidden: hidden)
        }
        cached = (version, generation, file, verdict)
        return verdict
    }
}
