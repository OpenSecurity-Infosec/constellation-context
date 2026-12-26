import ContextDomain
import Foundation

/// The three switches in the more panel. Settings names:
/// general.vimMode, general.typewriterScroll, general.spelling.
enum MoreSwitch: String, CaseIterable {
    case vim = "general.vimMode"
    case typewriter = "general.typewriterScroll"
    case spelling = "general.spelling"

    /// The switches the panel shows. All three act: Vim in `VimSwitch`, the
    /// other two in the editor (`EditorSwitches`).
    static let shown: [MoreSwitch] = [.vim, .typewriter, .spelling]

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
    @MainActor var liveValue: Bool {
        switch self {
        case .vim: ContextSettings.shared.general.vimMode
        case .typewriter: ContextSettings.shared.general.typewriterScroll
        case .spelling: ContextSettings.shared.general.spelling
        }
    }

    /// Sets the value in the live settings and tells what reads it. Does not
    /// save, so a test can use it.
    @MainActor func store(_ on: Bool) {
        switch self {
        case .vim:
            ContextSettings.shared.general.vimMode = on
            VimSwitch.isOn = on
        case .typewriter:
            ContextSettings.shared.general.typewriterScroll = on
            EditorSwitches.didChange()
        case .spelling:
            ContextSettings.shared.general.spelling = on
            EditorSwitches.didChange()
        }
    }

    @MainActor func setLive(_ on: Bool) {
        store(on)
        ContextSettings.shared.save()
        NotificationCenter.default.post(name: MoreSwitches.changed, object: self)
    }
}
