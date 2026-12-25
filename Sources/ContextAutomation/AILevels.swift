import ContextDomain
import ContextStore
import Foundation

/// Reads what each AI may do from the app's settings file. Never writes it:
/// no tool can change a level.
///
/// An AI's name is what it calls itself, and any program the person runs could
/// use another's, or write the files directly. So this guards against
/// mistakes and is not a wall.
public struct AILevels: Sendable {
    private let settings: @Sendable () -> AIsSettings

    /// The file is read again for every question, so a change in Settings
    /// counts from the next call. Missing or damaged, it lets every AI read.
    public init(settingsURL: URL) {
        settings = { ContextSettings.load(from: settingsURL).ais }
    }

    private init() { settings = { AIsSettings() } }

    /// Looks at no file.
    public static let readsOnly = AILevels()

    func grant(for agent: String?) -> AIGrant { settings().grant(for: agent) }
}

/// `clientInfo.name` as the name an AI's level and turns are kept under.
enum AgentName {
    /// One line of at most 64 characters without anything hidden. Nil when
    /// nothing is left.
    static func clean(_ name: String?) -> String? {
        guard let name else { return nil }
        // An empty Braille cell looks like a space and isn't one.
        let start = String(String.UnicodeScalarView(name.unicodeScalars.prefix(1_000).map { $0 == "\u{2800}" ? " " : $0 }))
        let line = CleanText.line(start, limit: 64)
        return line.isEmpty ? nil : line
    }
}
