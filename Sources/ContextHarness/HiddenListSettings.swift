import ContextDomain
import ContextVault
import Foundation

extension HiddenList {
    /// "No AI ever sees" from the app's settings file.
    public static func settings(_ url: URL) -> HiddenList {
        HiddenList(settingsURL: url) { try ContextSettings.noAIEverSees(in: $0) }
    }
}
