import Foundation

/// The editor parts a feature adds to every page, by feature. `PlainTextEditor`
/// asks for them once when a page is made. With none registered a page is
/// what it was before.
@MainActor
enum EditorExtensionRegistry {
    private static var makers: [(id: String, make: (ContextTextView) -> EditorExtension)] = []

    /// Once for each id: a second window asking again changes nothing.
    static func register(id: String, make: @escaping (ContextTextView) -> EditorExtension) {
        guard !makers.contains(where: { $0.id == id }) else { return }
        makers.append((id, make))
    }

    static func make(for view: ContextTextView) -> [EditorExtension] { makers.map { $0.make(view) } }

    static func isRegistered(_ id: String) -> Bool { makers.contains { $0.id == id } }
}
