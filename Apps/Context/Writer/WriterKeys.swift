import AppKit
import ContextDomain

/// What a key does to a suggestion.
enum WriterKey: Equatable {
    case takeAll, takeWord, nextModel, previousModel, suggestNow, clear
}

/// Reads the four writer keys from Settings → Keys, with ⌃⇧⇥ and Esc fixed.
struct WriterKeys: Equatable {
    var takeAll: KeyChord
    var takeWord: KeyChord
    var nextModel: KeyChord
    var suggestNow: KeyChord

    init(_ general: GeneralSettings) {
        func chord(_ action: KeyAction) -> KeyChord {
            KeyChord(parsing: general.key(for: action)) ?? KeyChord(parsing: action.defaultKey) ?? KeyChord(key: "tab")
        }
        takeAll = chord(.takeSuggestion)
        takeWord = chord(.takeOneWord)
        nextModel = chord(.nextModel)
        suggestNow = chord(.suggestNow)
    }

    /// The key an event is, when the writer has a use for it. `showing` is
    /// whether a suggestion is on the page: only the keys that ask or move
    /// through models work without one.
    func key(for event: NSEvent, showing: Bool) -> WriterKey? {
        guard let chord = KeyChord(event: event) else { return nil }
        if chord == suggestNow { return .suggestNow }
        guard showing else { return nil }
        if chord == KeyChord(key: "escape") { return .clear }
        if chord == takeAll { return .takeAll }
        if chord == takeWord { return .takeWord }
        if chord == nextModel { return .nextModel }
        // The model before: the next key with Shift added.
        if !nextModel.shift, chord == KeyChord(control: nextModel.control, option: nextModel.option, command: nextModel.command, shift: true, key: nextModel.key) {
            return .previousModel
        }
        return nil
    }
}
