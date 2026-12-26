import ContextDomain
import Foundation

/// The three switches in the more panel. Settings names:
/// general.vimMode, general.typewriterScroll, general.spelling.
enum MoreSwitch: String, CaseIterable {
    case vim = "general.vimMode"
    case typewriter = "general.typewriterScroll"
    case spelling = "general.spelling"

    /// The switches the panel shows. Typewriter scroll and Spelling are left
    /// out until feat/editor-extensions makes the editor react to them: a
    /// control that does nothing is never shown. Add them back here then.
    static let shown: [MoreSwitch] = [.vim]

    var title: String {
        switch self {
        case .vim: "Vim mode"
        case .typewriter: "Typewriter scroll"
        case .spelling: "Spelling"
        }
    }

    var identifier: String {
        switch self {
        case .vim: "more.vim"
        case .typewriter: "more.typewriter"
        case .spelling: "more.spelling"
        }
    }
}

/// Reads and writes the switches. `live` is the real settings; tests give
/// their own, so nothing touches the real settings file.
@MainActor
struct MoreSwitches {
    var read: (MoreSwitch) -> Bool
    var write: (MoreSwitch, Bool) -> Void

    static let changed = Notification.Name("ContextMoreSwitchChanged")

    static let live = MoreSwitches(
        read: { $0.liveValue },
        write: { $0.setLive($1) }
    )
}

extension MoreSwitch {
    // FALLBACK, drop on merge with feat/editor-extensions: that branch adds
    // `general.typewriterScroll` and `general.spelling` to `GeneralSettings`.
    // Then these two read and write `ContextSettings.shared.general` like
    // vim does, and `fallbackKey` and `defaults` go.
    private static var defaults: UserDefaults { .standard }
    private var fallbackKey: String { "ContextMoreSwitch." + rawValue }

    @MainActor var liveValue: Bool {
        switch self {
        case .vim: ContextSettings.shared.general.vimMode
        case .typewriter: Self.defaults.bool(forKey: fallbackKey)
        case .spelling: Self.defaults.object(forKey: fallbackKey) as? Bool ?? true
        }
    }

    @MainActor func setLive(_ on: Bool) {
        switch self {
        case .vim:
            ContextSettings.shared.general.vimMode = on
            ContextSettings.shared.save()
            VimSwitch.isOn = on
        case .typewriter, .spelling:
            Self.defaults.set(on, forKey: fallbackKey)
        }
        NotificationCenter.default.post(name: MoreSwitches.changed, object: self)
    }
}
