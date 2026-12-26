import AppKit
import ContextDomain

/// Circle part of a board and ask about it (board 15). The work is in
/// `Apps/Context/Ask`; this only puts the item in the Window menu.
enum AskFeature: Feature {
    static let menuID = "ask.circle"

    static func install(_ host: FeatureHost) {
        let chord = KeyChord(parsing: ContextSettings.shared.general.key(for: .circleAndAsk))
            ?? KeyChord(command: true, shift: true, key: "a")
        var modifiers: NSEvent.ModifierFlags = []
        if chord.command { modifiers.insert(.command) }
        if chord.shift { modifiers.insert(.shift) }
        if chord.option { modifiers.insert(.option) }
        if chord.control { modifiers.insert(.control) }
        host.addWindowMenuItem(FeatureMenuItem(id: menuID, title: "Circle and Ask…", key: chord.key, modifiers: modifiers) { controller in
            controller.circleAndAsk()
        })
    }
}
