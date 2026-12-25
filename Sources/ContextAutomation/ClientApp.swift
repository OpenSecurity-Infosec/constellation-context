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
    /// How `clientInfo.name` in `initialize` starts, in small letters. Empty
    /// when we haven't seen what the app calls itself.
    let clientName: String
    public let pictures: Pictures
    public let size: PictureSize

    var takesPictures: Bool { pictures != .no }

    public static let unknown = ClientApp(title: "Unknown", clientName: "", pictures: .unknown, size: .standard)

    public static let table: [ClientApp] = [
        // "When an MCP tool returns a PNG, JPEG, GIF, or WebP image, Claude
        // sees the image inline", and it scales it down for older models:
        // https://code.claude.com/docs/en/mcp
        // The name was read from the `initialize` of version 2.1.352.
        ClientApp(title: "Claude Code", clientName: "claude-code", pictures: .yes, size: .large),
        // Pictures only with the beta header mcp-client-2026-11-21, which a
        // server can't see. Without it Claude gets a line of text instead:
        // https://platform.claude.com/docs/en/agents-and-tools/mcp-connector
        ClientApp(title: "Claude API connector", clientName: "", pictures: .unknown, size: .standard),
        // OpenAI's pages don't say, and people report both.
        ClientApp(title: "ChatGPT", clientName: "", pictures: .unknown, size: .standard),
        // Reads text only today (sprint card A1). The name is a guess until
        // it connects. If it is wrong, the app gets the safe answer.
        ClientApp(title: "Servitor", clientName: "servitor", pictures: .no, size: .standard),
        // Not tested.
        ClientApp(title: "OS Chat", clientName: "", pictures: .unknown, size: .standard),
    ]

    static func named(_ name: String?) -> ClientApp {
        guard let name = name?.lowercased() else { return unknown }
        return table.first { !$0.clientName.isEmpty && name.hasPrefix($0.clientName) } ?? unknown
    }
}

/// Remembers who connected. `initialize` sets it, later calls read it.
final class ClientSession: @unchecked Sendable {
    private let lock = NSLock()
    private var current = ClientApp.unknown

    var app: ClientApp {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}
