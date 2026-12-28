import ContextVault
import Foundation

/// Parts that other features add to the page of a code file, the way
/// `EditorExtensionRegistry` does it for a note. They come after code mode.
@MainActor
enum CodePageParts {
    private static var makers: [(id: String, make: (CodeFileModel) -> EditorExtension)] = []

    /// Once for each id: a second window asking again changes nothing.
    static func register(id: String, make: @escaping (CodeFileModel) -> EditorExtension) {
        guard !makers.contains(where: { $0.id == id }) else { return }
        makers.append((id, make))
    }

    static func make(for model: CodeFileModel) -> [EditorExtension] { makers.map { $0.make(model) } }

    static func isRegistered(_ id: String) -> Bool { makers.contains { $0.id == id } }
}

/// Where a code file is, for a part that has to ask who may read it.
struct CodePlace: Sendable {
    var vault: BaseVault
    var file: URL
}
