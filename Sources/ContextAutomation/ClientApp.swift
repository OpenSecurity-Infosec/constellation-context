import ContextDocuments
import Foundation

/// What each app does with a picture in a tool's answer.
///
/// A row says more than "unknown" only with a source or a test behind it. An
/// app we know nothing about gets the safe answer: pictures at the smaller
/// size, each with a line of text beside it.
public struct ClientApp: Sendable, Equatable {
    public enum Pictures: Sendable, Equatable { case yes, no, unknown }

    public let title: String
    /// `clientInfo.name` in `initialize`, exactly.
    let clientName: String
    public let pictures: Pictures
    public let size: PictureSize

    public var takesPictures: Bool { pictures != .no }

    public static let unknown = ClientApp(title: "Unknown", clientName: "", pictures: .unknown, size: .standard)
    /// For a copy the person pastes somewhere: words, and no pictures.
    public static let wordsOnly = ClientApp(title: "Words only", clientName: "", pictures: .no, size: .standard)

    /// ChatGPT, OS Chat and the Claude API connector have no row: nobody has
    /// shown what they accept or what they call themselves.
    public static let table: [ClientApp] = [
        // "When an MCP tool returns a PNG, JPEG, GIF, or WebP image, Claude
        // sees the image inline", and it scales it down for older models:
        // https://code.claude.com/docs/en/mcp
        // The name was read from the `initialize` of version 2.1.352.
        ClientApp(title: "Claude Code", clientName: "claude-code", pictures: .yes, size: .large),
        // Reads text only today (sprint card A1). The name is a guess until
        // it connects. If it is wrong, the app gets the safe answer.
        ClientApp(title: "Servitor", clientName: "servitor", pictures: .no, size: .standard),
    ]

    /// The row for a name as a person may write it: "Claude Code" is
    /// "claude-code". Nil when nothing is known about that AI.
    public static func written(_ name: String) -> ClientApp? {
        let plain = String(name.trimmingCharacters(in: .whitespaces).lowercased().map { $0 == " " || $0 == "_" ? "-" : $0 })
        return table.first { $0.clientName == plain }
    }

    /// The name its app gives when it connects, which is what a pack's list holds.
    public var listName: String { clientName }

    static func named(_ name: String?) -> ClientApp {
        table.first { $0.clientName == name } ?? unknown
    }
}

/// Remembers who connected. `initialize` sets it, later calls read it.
final class ClientSession: @unchecked Sendable {
    private let lock = NSLock()
    private var current = ClientApp.unknown
    private var name: String?
    private var named = false

    var app: ClientApp {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    /// Set once, by the first `initialize`: a later one with another name
    /// would otherwise bring another AI's level with it, and no name at all
    /// counts as the first answer too.
    var agent: String? {
        get { lock.withLock { name } }
        set {
            lock.withLock {
                guard !named else { return }
                named = true
                name = newValue
            }
        }
    }
}
