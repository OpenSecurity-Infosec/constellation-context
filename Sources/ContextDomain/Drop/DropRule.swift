import Foundation

/// What one thing becomes when it is dropped on another. This table is all
/// there is: what isn't in it is dropped as it always was. A rule is listed
/// only when it works, because the person is shown this list.
public struct DropRule: Equatable, Sendable, Identifiable {
    /// What is dragged.
    public enum Thing: String, Sendable, CaseIterable { case photo, error }
    /// What it is held over.
    public enum Place: String, Sendable, CaseIterable {
        /// A table of notes inside a note.
        case table
        /// A code file that is open.
        case code
    }

    public enum Makes: String, Sendable { case rows, fix }

    public let from: Thing
    public let onto: Place
    public let makes: Makes
    /// How the list says it: "A photo on a table", and what comes of it.
    public let title: String
    public let outcome: String

    public var id: String { from.rawValue + "." + onto.rawValue }

    public static let all: [DropRule] = [
        DropRule(from: .photo, onto: .table, makes: .rows, title: "A photo on a table", outcome: "New rows"),
        DropRule(from: .error, onto: .code, makes: .fix, title: "An error on a file", outcome: "The fix, shown first"),
    ]

    public static func rule(from thing: Thing, onto place: Place) -> DropRule? {
        all.first { $0.from == thing && $0.onto == place }
    }
}
