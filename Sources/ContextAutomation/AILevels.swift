import ContextDomain
import ContextHarness
import ContextStore
import ContextVault
import Foundation

/// Reads from the app's settings file what each AI may do and what none may see.
/// Never writes it: no tool can change either.
///
/// An AI's name is what it calls itself, and any program the person runs could
/// use another's, or write the files directly. So this guards against
/// mistakes and is not a wall.
public struct AILevels: Sendable {
    private let settings: @Sendable () -> AIsSettings
    /// "No AI ever sees" from the same file. Nil when this looks at no file;
    /// the vault's own list counts then.
    public let hiddenList: HiddenList?

    /// The file is read again for every question, so a change in Settings
    /// counts from the next call. Missing or damaged, it gives every AI the
    /// lowest level, and damaged, `hiddenList` stops every tool.
    public init(settingsURL: URL) {
        hiddenList = .settings(settingsURL)
        settings = {
            guard let data = try? Data(contentsOf: settingsURL), ContextSettings.hasEachKeyOnce(data),
                  let all = try? JSONDecoder().decode(ContextSettings.self, from: data) else { return AIsSettings() }
            return all.ais
        }
    }

    private init() {
        settings = { AIsSettings() }
        hiddenList = nil
    }

    /// Looks at no file.
    public static let readsOnly = AILevels()

    func grant(for agent: String?) -> AIGrant { settings().grant(for: agent) }
}
