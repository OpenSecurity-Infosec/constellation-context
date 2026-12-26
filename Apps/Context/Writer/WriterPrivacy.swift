import ContextVault
import Foundation

/// Whether a model may be sent what is on this page. It is the app's one
/// check (`ContextWindowController.mayRead`: the words, the folder and the
/// person's own list), asked of the text as it is now. Anything unknown
/// says no: no note, no vault, a list that cannot be read.
///
/// The suggester asks on every key, so the answer is kept until the text
/// changes or `lifetime` seconds pass. A note made private is caught on its
/// next change, and a changed list within `lifetime`.
@MainActor
final class WriterPrivacy {
    struct Source {
        var text: () -> String?
        var file: () -> URL?
        var vault: () -> BaseVault?
        /// False when the page shows no note of the vault.
        var hasNote: () -> Bool
    }

    static let lifetime: TimeInterval = 0.25

    private let source: Source
    private let now: () -> Date
    private var version = 0
    private var cached: (version: Int, at: Date, verdict: Bool)?
    /// How often the check really ran. For tests.
    private(set) var checks = 0

    init(_ source: Source, now: @escaping () -> Date = Date.init) {
        self.source = source
        self.now = now
    }

    /// The text changed.
    func textChanged() { version += 1 }

    func mayRead() -> Bool {
        if let cached, cached.version == version, now().timeIntervalSince(cached.at) < Self.lifetime { return cached.verdict }
        let verdict = ask()
        cached = (version, now(), verdict)
        return verdict
    }

    private func ask() -> Bool {
        checks += 1
        guard source.hasNote(), let text = source.text(), let vault = source.vault() else { return false }
        return ContextWindowController.mayRead(text, of: source.file(), in: vault)
    }
}
