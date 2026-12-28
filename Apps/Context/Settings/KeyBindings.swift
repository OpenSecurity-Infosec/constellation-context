import AppKit
import ContextDomain
import Observation

/// A key and the keys held with it, as the Keys column shows and saves it.
/// Saved as names joined by `+` in a fixed order (`command+shift+a`), the
/// way `KeyAction.defaultKey` is written.
struct KeyChord: Equatable, Hashable, Sendable {
    var control = false
    var option = false
    var command = false
    var shift = false
    /// A letter, digit or symbol as itself, or a name: tab, return, space,
    /// escape, delete, left, right, up, down, f1 to f12.
    var key: String

    init(control: Bool = false, option: Bool = false, command: Bool = false, shift: Bool = false, key: String) {
        self.control = control
        self.option = option
        self.command = command
        self.shift = shift
        self.key = key
    }

    /// Reads `command+shift+a`. Any order, any case; nil when the key is
    /// unknown or missing, so a hand-edited file never breaks a shortcut.
    init?(parsing text: String) {
        var chord = KeyChord(key: "")
        var key: String?
        let names = text.lowercased().split(separator: "+").map(String.init)
        for name in names {
            switch name {
            case "control", "ctrl": chord.control = true
            case "option", "alt": chord.option = true
            case "command", "cmd": chord.command = true
            case "shift": chord.shift = true
            default:
                guard key == nil, KeyChord.code(for: name) != nil else { return nil }
                key = name
            }
        }
        guard let key else { return nil }
        chord.key = key
        self = chord
    }

    /// The key a keyboard event makes, or nil for a key not in the table
    /// (and for a modifier alone).
    init?(event: NSEvent) {
        guard let name = KeyChord.name(for: UInt32(event.keyCode)) else { return nil }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        self.init(
            control: flags.contains(.control), option: flags.contains(.option),
            command: flags.contains(.command), shift: flags.contains(.shift), key: name
        )
    }

    var canonical: String {
        var parts: [String] = []
        if control { parts.append("control") }
        if option { parts.append("option") }
        if command { parts.append("command") }
        if shift { parts.append("shift") }
        parts.append(key)
        return parts.joined(separator: "+")
    }

    /// As drawn on the key chip: ⌃⌥⌘⇧ and the key.
    var display: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (command ? "⌘" : "") + (shift ? "⇧" : "") + Self.glyph(key)
    }

    /// Said aloud by VoiceOver.
    var spoken: String {
        var parts: [String] = []
        if control { parts.append("Control") }
        if option { parts.append("Option") }
        if command { parts.append("Command") }
        if shift { parts.append("Shift") }
        parts.append(Self.spokenKey(key))
        return parts.joined(separator: " ")
    }

    /// Whether it fires while you type: a shortcut needs ⌘, ⌥ or ⌃ (or is a
    /// function key).
    var hasModifier: Bool { control || option || command || key.hasPrefix("f") && key.count > 1 && Int(key.dropFirst()) != nil }

    // MARK: Menu and Carbon forms

    var menuKeyEquivalent: String {
        switch key {
        case "tab": "\t"
        case "return": "\r"
        case "space": " "
        case "escape": "\u{1B}"
        case "delete": "\u{8}"
        case "left": String(UnicodeScalar(NSLeftArrowFunctionKey) ?? " ")
        case "right": String(UnicodeScalar(NSRightArrowFunctionKey) ?? " ")
        case "up": String(UnicodeScalar(NSUpArrowFunctionKey) ?? " ")
        case "down": String(UnicodeScalar(NSDownArrowFunctionKey) ?? " ")
        default:
            if key.hasPrefix("f"), let n = Int(key.dropFirst()), (1...12).contains(n),
               let scalar = UnicodeScalar(NSF1FunctionKey + n - 1)
            {
                String(scalar)
            } else {
                key
            }
        }
    }

    var menuModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if control { flags.insert(.control) }
        if option { flags.insert(.option) }
        if command { flags.insert(.command) }
        if shift { flags.insert(.shift) }
        return flags
    }

    /// Carbon modifier bits for the global hotkey.
    var carbonModifiers: UInt32 {
        (command ? 0x0100 : 0) | (shift ? 0x0200 : 0) | (option ? 0x0800 : 0) | (control ? 0x1000 : 0)
    }

    var keyCode: UInt32? { Self.code(for: key) }

    init?(keyCode: UInt32, carbonModifiers: UInt32) {
        guard let name = Self.name(for: keyCode) else { return nil }
        self.init(
            control: carbonModifiers & 0x1000 != 0, option: carbonModifiers & 0x0800 != 0,
            command: carbonModifiers & 0x0100 != 0, shift: carbonModifiers & 0x0200 != 0, key: name
        )
    }

    // MARK: Table (US layout key codes)

    private static let codes: [(String, UInt32)] = [
        ("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9),
        ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17),
        ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("6", 22), ("5", 23), ("=", 24), ("9", 25), ("7", 26),
        ("-", 27), ("8", 28), ("0", 29), ("]", 30), ("o", 31), ("u", 32), ("[", 33), ("i", 34), ("p", 35),
        ("return", 36), ("l", 37), ("j", 38), ("'", 39), ("k", 40), (";", 41), ("\\", 42), (",", 43),
        ("/", 44), ("n", 45), ("m", 46), (".", 47), ("tab", 48), ("space", 49), ("`", 50), ("delete", 51),
        ("escape", 53), ("f5", 96), ("f6", 97), ("f7", 98), ("f3", 99), ("f8", 100), ("f9", 101),
        ("f11", 103), ("f10", 109), ("f12", 111), ("f4", 118), ("f2", 120), ("f1", 122),
        ("left", 123), ("right", 124), ("down", 125), ("up", 126),
    ]

    static func code(for name: String) -> UInt32? { codes.first { $0.0 == name }?.1 }
    static func name(for code: UInt32) -> String? { codes.first { $0.1 == code }?.0 }

    private static func glyph(_ key: String) -> String {
        switch key {
        case "tab": "⇥"
        case "return": "↵"
        case "space": "Space"
        case "escape": "⎋"
        case "delete": "⌫"
        case "left": "←"
        case "right": "→"
        case "up": "↑"
        case "down": "↓"
        default: key.uppercased()
        }
    }

    private static func spokenKey(_ key: String) -> String {
        switch key {
        case "tab": "Tab"
        case "return": "Return"
        case "space": "Space"
        case "escape": "Escape"
        case "delete": "Delete"
        case "left": "Left arrow"
        case "right": "Right arrow"
        case "up": "Up arrow"
        case "down": "Down arrow"
        case ",": "Comma"
        case ".": "Period"
        case "\\": "Backslash"
        case "/": "Slash"
        case ";": "Semicolon"
        case "'": "Apostrophe"
        case "-": "Minus"
        case "=": "Equals"
        case "[": "Left bracket"
        case "]": "Right bracket"
        case "`": "Grave accent"
        default: key.uppercased()
        }
    }
}

/// The keys the Keys column can change. Each one has a real action in this
/// build: the others on the board wait for their features and are not shown.
enum KeySlot: String, CaseIterable, Sendable {
    case openContext, findOrDo, openSettings
    case takeSuggestion, takeOneWord, nextModel, suggestNow
    case circleAndAsk, askHere, whatTheAIGets

    /// The groups of the column, in order. The first has no heading.
    static let groups: [(title: String?, slots: [KeySlot])] = [
        (nil, [.openContext, .findOrDo, .openSettings]),
        ("While you write", [.takeSuggestion, .takeOneWord, .nextModel, .suggestNow]),
        ("With an AI", [.circleAndAsk, .askHere, .whatTheAIGets]),
    ]

    var title: String {
        switch self {
        case .openContext: "Open Context from anywhere"
        case .findOrDo: "Find or do anything"
        case .openSettings: "Open these settings"
        case .takeSuggestion: "Take the suggestion"
        case .takeOneWord: "Take one word of it"
        case .nextModel: "See another model’s version"
        case .suggestNow: "Ask for one now"
        case .circleAndAsk: "Circle something and ask"
        case .askHere: "Ask about this note"
        case .whatTheAIGets: "See what the AI gets"
        }
    }

    var defaultChord: KeyChord {
        guard let action else { return KeyChord(option: true, key: "a") }
        return KeyChord(parsing: action.defaultKey) ?? KeyChord(key: "")
    }

    /// The name saved in `general.keys`; `openContext` is saved as the two
    /// hotkey fields instead.
    var action: KeyAction? {
        switch self {
        case .openContext: nil
        case .findOrDo: .findOrDo
        case .openSettings: .openSettings
        case .takeSuggestion: .takeSuggestion
        case .takeOneWord: .takeOneWord
        case .nextModel: .nextModel
        case .suggestNow: .suggestNow
        case .circleAndAsk: .circleAndAsk
        case .askHere: .askHere
        case .whatTheAIGets: .whatTheAIReads
        }
    }

    /// The menu items that carry the key: by action, or by identifier for the
    /// items that run a closure. The writer reads its four from the settings,
    /// and the open key is a hotkey.
    private var menuNames: Set<String> {
        switch self {
        case .findOrDo: ["toggleFinder:", "note.search"]
        case .openSettings: ["showSettings:"]
        case .circleAndAsk: ["feature.ask.circle"]
        case .askHere: ["note.ask"]
        case .whatTheAIGets: ["note.aiGets"]
        case .openContext, .takeSuggestion, .takeOneWord, .nextModel, .suggestNow: []
        }
    }

    func owns(selector: String, identifiers: Set<String>) -> Bool {
        menuNames.contains(selector) || !menuNames.isDisjoint(with: identifiers)
    }

    /// Only works while a suggestion shows, so ⇥ alone is free to be used.
    var needsASuggestion: Bool { [.takeSuggestion, .takeOneWord, .nextModel].contains(self) }

    /// The model's id for undo names and find.
    var settingID: String { self == .openContext ? "hotKeyCode" : "general.keys" }
    /// Its own row in the Keys column.
    var rowID: String { "general.keys.\(rawValue)" }

    /// The first key in the column whose name has every word of `query`.
    static func found(by query: String) -> KeySlot? {
        let words = query.split(separator: " ")
        guard !words.isEmpty else { return nil }
        return groups.flatMap(\.slots).first { slot in
            slot != .openContext && words.allSatisfy { slot.title.localizedCaseInsensitiveContains($0) }
        }
    }
}

/// What a key chord is saved as: the two hotkey fields and the changed keys.
struct KeyState: Equatable, Sendable {
    var hotKeyCode: UInt32
    var hotKeyModifiers: UInt32
    var keys: SettingsMap<String>

    init(_ settings: ContextSettings) {
        hotKeyCode = settings.hotKeyCode
        hotKeyModifiers = settings.hotKeyModifiers
        keys = settings.general.keys
    }

    func chord(_ slot: KeySlot) -> KeyChord {
        guard let action = slot.action else {
            return KeyChord(keyCode: hotKeyCode, carbonModifiers: hotKeyModifiers) ?? slot.defaultChord
        }
        return KeyChord(parsing: keys[action.rawValue] ?? action.defaultKey) ?? slot.defaultChord
    }

    var isDefault: Bool { KeySlot.allCases.allSatisfy { chord($0) == $0.defaultChord } }

    mutating func set(_ chord: KeyChord, for slot: KeySlot) {
        if let action = slot.action {
            keys[action.rawValue] = chord == slot.defaultChord ? nil : chord.canonical
        } else {
            hotKeyCode = chord.keyCode ?? hotKeyCode
            hotKeyModifiers = chord.carbonModifiers
        }
    }

    /// Every key back as shipped. Keys of actions this build doesn't draw
    /// are cleared too, so "Reset all keys" means all of them.
    mutating func resetAll() {
        hotKeyCode = ContextSettings().hotKeyCode
        hotKeyModifiers = ContextSettings().hotKeyModifiers
        for name in keys.names { keys[name] = nil }
    }

    func write(to settings: inout ContextSettings) {
        settings.hotKeyCode = hotKeyCode
        settings.hotKeyModifiers = hotKeyModifiers
        // Only the names that differ are touched, so keys of other
        // actions and unknown entries in the file stay as they were.
        for name in Set(keys.names).union(settings.general.keys.names) {
            if settings.general.keys[name] != keys[name] { settings.general.keys[name] = keys[name] }
        }
    }
}

/// A menu item's key, for clash checks.
struct MenuKey: Equatable, Sendable {
    var title: String
    var chord: KeyChord
    /// The item's action and identifiers, so a slot never clashes with its own item.
    var selector: String
    var identifiers: Set<String> = []
}

/// The keys as tooltips name them. A view that reads one is drawn again when
/// the key changes.
@MainActor
@Observable
final class KeyHints {
    static let shared = KeyHints()
    var state = KeyState(ContextSettings.shared)

    func text(_ slot: KeySlot) -> String { state.chord(slot).display }
}

/// Checking a chosen key and putting the chosen keys to work.
@MainActor
enum KeyBindings {
    /// Keys macOS keeps for itself; a hotkey there would never arrive.
    static let reserved: [(chord: KeyChord, what: String)] = [
        (KeyChord(command: true, key: "space"), "Spotlight"),
        (KeyChord(command: true, key: "tab"), "switching apps"),
        (KeyChord(command: true, key: "h"), "hiding the app"),
        (KeyChord(command: true, key: "m"), "minimizing a window"),
        (KeyChord(command: true, key: "w"), "closing a window"),
        (KeyChord(command: true, key: "`"), "switching windows"),
    ]

    /// Context's own fixed global hotkey (screen text), registered in
    /// `ContextHotKeys.install`. A second registration would fail silently.
    static let screenTextChord = KeyChord(option: true, shift: true, key: "s")

    /// One plain sentence when `chord` can't be used for `slot`, else nil.
    static func refusal(
        for chord: KeyChord, slot: KeySlot, state: KeyState, menu: [MenuKey]
    ) -> String? {
        if chord.key == "escape", !chord.hasModifier {
            return "Escape is for cancelling. Pick another key."
        }
        if !chord.hasModifier, !(slot.needsASuggestion && chord == KeyChord(key: "tab")) {
            return "Hold ⌘, ⌥ or ⌃ with it, or it would fire while you type."
        }
        for other in KeySlot.allCases where other != slot && state.chord(other) == chord {
            return "\(chord.display) is already “\(other.title)”. Pick another key."
        }
        // ⇧ with the next model's key goes back one (`WriterKeys`).
        var back = state.chord(.nextModel)
        if slot != .nextModel, !back.shift {
            back.shift = true
            if chord == back { return "\(chord.display) already goes back one model. Pick another key." }
        }
        if chord == screenTextChord {
            return "\(chord.display) is already how Context reads text from the screen. Pick another key."
        }
        if let hit = reserved.first(where: { $0.chord == chord }) {
            return "\(chord.display) belongs to macOS for \(hit.what). Pick another key."
        }
        if let hit = menu.first(where: { $0.chord == chord && !slot.owns(selector: $0.selector, identifiers: $0.identifiers) }) {
            return "\(chord.display) is already “\(hit.title)”. Pick another key."
        }
        return nil
    }

    /// Every menu item that has a key, hidden ones too.
    static func liveMenuKeys() -> [MenuKey] {
        var found: [MenuKey] = []
        func walk(_ menu: NSMenu) {
            // Some menus are only filled when they open.
            menu.delegate?.menuNeedsUpdate?(menu)
            for item in menu.items {
                if let sub = item.submenu { walk(sub) }
                guard !item.keyEquivalent.isEmpty, let action = item.action,
                      let chord = chord(of: item)
                else { continue }
                found.append(MenuKey(title: item.title, chord: chord, selector: NSStringFromSelector(action), identifiers: identifiers(of: item)))
            }
        }
        if let main = NSApp?.mainMenu { walk(main) }
        return found
    }

    static func chord(of item: NSMenuItem) -> KeyChord? {
        let flags = item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask)
        var key = item.keyEquivalent
        var shift = flags.contains(.shift)
        // An upper-case letter means ⇧ with that letter.
        if key.count == 1, key != key.lowercased() { key = key.lowercased(); shift = true }
        let name: String
        switch key {
        case "\t": name = "tab"
        case "\r": name = "return"
        case " ": name = "space"
        case "\u{1B}": name = "escape"
        case "\u{8}", "\u{7F}": name = "delete"
        default:
            if let scalar = key.unicodeScalars.first, key.unicodeScalars.count == 1 {
                switch Int(scalar.value) {
                case NSLeftArrowFunctionKey: name = "left"
                case NSRightArrowFunctionKey: name = "right"
                case NSUpArrowFunctionKey: name = "up"
                case NSDownArrowFunctionKey: name = "down"
                case NSF1FunctionKey...NSF12FunctionKey: name = "f\(Int(scalar.value) - NSF1FunctionKey + 1)"
                default: name = key
                }
            } else {
                return nil
            }
        }
        guard KeyChord.code(for: name) != nil else { return nil }
        return KeyChord(
            control: flags.contains(.control), option: flags.contains(.option),
            command: flags.contains(.command), shift: shift, key: name
        )
    }

    /// Puts the saved keys on the menu items and the global hotkey. Called
    /// at launch and after every change, so a changed key works at once.
    static func applyLive(_ settings: ContextSettings = ContextSettings.shared) {
        applyMenu(settings, to: NSApp?.mainMenu)
        KeyHints.shared.state = KeyState(settings)
        ContextHotKeys.reload()
    }

    static func applyMenu(_ settings: ContextSettings, to menu: NSMenu?) {
        guard let menu else { return }
        apply(settings, to: menu.items)
    }

    /// Puts the saved keys on the items that carry them, and on the items in
    /// their submenus. Menus filled when they open ask for this each time.
    static func apply(_ settings: ContextSettings, to items: [NSMenuItem]) {
        let state = KeyState(settings)
        for item in items {
            if let sub = item.submenu { apply(settings, to: sub.items) }
            // The hidden second ⌘F stays as it is.
            guard let action = item.action, !item.isHidden else { continue }
            let (selector, names) = (NSStringFromSelector(action), identifiers(of: item))
            guard let slot = KeySlot.allCases.first(where: { $0.owns(selector: selector, identifiers: names) }) else { continue }
            let chord = state.chord(slot)
            item.keyEquivalent = chord.menuKeyEquivalent
            item.keyEquivalentModifierMask = chord.menuModifiers
        }
    }

    private static func identifiers(of item: NSMenuItem) -> Set<String> {
        Set([item.identifier?.rawValue, item.accessibilityIdentifier()].compactMap { $0 }.filter { !$0.isEmpty })
    }
}

/// Listens for the next key chord while a key chip is being changed.
/// The global hotkey is switched off meanwhile, so pressing it records it
/// instead of toggling the window.
@MainActor
final class KeyRecorder {
    private var monitor: Any?
    private var onDone: ((KeyChord?) -> Void)?

    var isRecording: Bool { monitor != nil }

    /// `done` gets the chord, or nil when Escape cancelled.
    func start(_ done: @escaping (KeyChord?) -> Void) {
        stop()
        onDone = done
        ContextHotKeys.uninstall()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            let handled = MainActor.assumeIsolated { self.take(event) }
            return handled ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        onDone = nil
        ContextHotKeys.reload()
    }

    /// True when the event was used (a key chord, or Escape).
    private func take(_ event: NSEvent) -> Bool {
        // A modifier on its own or a key not in the table is let through.
        guard let chord = KeyChord(event: event) else { return false }
        let done = onDone
        stop()
        done?(chord.key == "escape" && !chord.hasModifier ? nil : chord)
        return true
    }

}
