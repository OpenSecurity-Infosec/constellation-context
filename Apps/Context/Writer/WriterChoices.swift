import Foundation

/// What the person chose by hand for a page: what must not go along there, and
/// what must. Also which model they were offered to put first, so that they
/// are asked once. In a small file of the app's own: nothing is written into
/// the note.
@MainActor
final class WriterChoices {
    struct Page: Codable, Equatable {
        var takenOut: [String] = []
        var added: [String] = []
        var isEmpty: Bool { takenOut.isEmpty && added.isEmpty }
    }

    private struct Stored: Codable {
        var pages: [String: Page] = [:]
        var offered: [String]?
    }

    static let shared = WriterChoices(file: WriterLedger.supportFolder?.appendingPathComponent("writer-pages.json"))

    private let file: URL?
    private var stored: Stored
    /// The file is there and could not be read: it is left as it is.
    private let isDamaged: Bool

    init(file: URL?) {
        self.file = file
        guard let file, FileManager.default.fileExists(atPath: file.path) else { (stored, isDamaged) = (Stored(), false); return }
        let read = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        (stored, isDamaged) = (read ?? Stored(), read == nil)
    }

    /// By the vault and the note's place in it.
    static func key(_ places: WriterPlaces) -> String { places.vault.root.path + "\n" + places.path }

    subscript(key: String) -> Page {
        get { stored.pages[key] ?? Page() }
        set {
            stored.pages[key] = newValue.isEmpty ? nil : newValue
            save()
        }
    }

    /// The models the person was offered to put first, whatever they said.
    var offered: Set<String> {
        get { Set(stored.offered ?? []) }
        set {
            stored.offered = newValue.sorted()
            save()
        }
    }

    private func save() {
        guard let file, !isDamaged, let data = try? JSONEncoder().encode(stored) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
