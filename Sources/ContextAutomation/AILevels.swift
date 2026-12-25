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
