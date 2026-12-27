import Foundation

/// Every setting, described once. A new field in `ContextSettings` or one of
/// its groups needs a line here; a test fails without it.
public enum SettingsRegistry {
    public static func info(_ id: String) -> SettingInfo? { all.first { $0.id == id } }

    /// Settings matching everything typed, best first. Titles count most, then
    /// the extra words, then the id. Ties keep registry order.
    public static func find(_ typed: String) -> [SettingInfo] {
        let query = split(typed)
        guard !query.isEmpty else { return [] }
        return all.enumerated()
            .compactMap { index, info in score(info, query).map { (index: index, score: $0, info: info) } }
            .sorted { ($1.score, $0.index) < ($0.score, $1.index) }
            .map(\.info)
    }

    /// Nil when any typed word matches nothing.
    private static func score(_ info: SettingInfo, _ query: [String]) -> Int? {
        let title = split(info.title)
        let words = info.words.flatMap(split)
        let id = split(info.id) + [fold(info.id)]
        var total = 0
        for word in query {
            let best = max(match(word, title, 60), match(word, words, 40), match(word, id, 20))
            guard best > 0 else { return nil }
            total += best
        }
        if title == query { total += 200 } else if title.starts(with: query) { total += 100 }
        return total
    }

    private static func match(_ typed: String, _ words: [String], _ weight: Int) -> Int {
        if words.contains(typed) { return weight }
        if words.contains(where: { $0.hasPrefix(typed) }) { return weight - 5 }
        // Inside a word only once there is enough to mean something.
        if typed.count >= 3, words.contains(where: { $0.contains(typed) }) { return weight / 4 }
        return 0
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0 != "'" && $0 != "’" }
    }

    private static func split(_ text: String) -> [String] {
        fold(text).split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    private static func setting(
        _ id: String, _ tab: SettingTab, _ title: String, _ words: [String], ai: Bool, why: String
    ) -> SettingInfo {
        SettingInfo(id: id, tab: tab, title: title, words: words, why: why, aiMayChange: ai)
    }

    public static let all: [SettingInfo] = [
        // General: the page
        setting("general.hideControls", .general, "Hide controls until the mouse is near",
                ["zen", "hover", "toolbar", "quiet", "buttons"], ai: true,
                why: "The text is the interface, but some people need the controls in view."),
        setting("general.vimMode", .general, "Vim mode",
                ["vi", "modal", "keys", "normal", "insert"], ai: true,
                why: "People who think in Vim keys write faster with them, and everyone else must never meet them."),
        setting("general.typewriterScroll", .general, "Typewriter scroll",
                ["center", "caret", "line", "scroll", "focus", "typewriter"], ai: true,
                why: "A line that stays at one height keeps the eyes still while you write."),
        setting("general.spelling", .general, "Spelling",
                ["spell", "check", "typo", "underline", "red", "grammar"], ai: true,
                why: "Some people want typos underlined as they type and some find it noisy."),
        setting("general.theme", .general, "Theme",
                ["color", "colors", "navy", "paper", "mocha", "forest", "dark", "light", "look", "appearance"], ai: true,
                why: "People write for hours in one look, so it has to suit their eyes and their room."),
        setting("fontSize", .general, "Text size",
                ["font", "bigger", "smaller", "zoom", "larger"], ai: true,
                why: "Comfortable reading size differs by person and by screen."),
        setting("general.newNotesOpenIn", .general, "New notes open in",
                ["pad", "scratch", "folder", "default"], ai: true,
                why: "A new note should land where the person looks for it first."),
        setting("pinOnTop", .general, "Keep the window on top",
                ["pin", "float", "above", "front"], ai: true,
                why: "A heads-up pad is only useful if a full-screen app does not cover it."),
        // General: how notes are taken
        setting("general.notesTaken", .general, "How notes are taken",
                ["fill in", "call", "meeting", "my lines", "never add"], ai: false,
                why: "Each person decides whether an AI may add to the notes they typed."),
        // General: where it lives
        setting("baseVaultPath", .general, "Vault",
                ["folder", "location", "where", "notes", "path"], ai: false,
                why: "The notes are the person's own files, so they choose the folder."),
        setting("clipboardHistory", .general, "Keep a copy of what I copy",
                ["clipboard", "history", "paste", "privacy"], ai: false,
                why: "Copies can be sensitive, so keeping them has to be a choice."),
        setting("lastExportDirectory", .general, "Export folder",
                ["save", "pdf", "markdown", "export"], ai: false,
                why: "Exports usually go to the same place, so Context remembers the last one."),
        setting("showMenuBarExtra", .general, "Show in the menu bar",
                ["icon", "status", "menubar"], ai: true,
                why: "Menu bar space is scarce and the open key works without it."),
        setting("showInDock", .general, "Show in the Dock",
                ["icon", "app switcher"], ai: true,
                why: "Context can live as an overlay alone or as an ordinary app."),
        // General: keys
        setting("hotKeyCode", .general, "Open Context from anywhere",
                ["hotkey", "shortcut", "key", "global", "summon"], ai: true,
                why: "The open key must not clash with another app the person uses."),
        setting("hotKeyModifiers", .general, "Keys held to open Context",
                ["hotkey", "shortcut", "modifier", "option", "command", "control"], ai: true,
                why: "The held keys are the other half of the open key and are saved apart from it."),
        setting("general.keys", .general, "Keys",
                ["shortcut", "keyboard", "hotkey", "rebind", "reset all keys", "find or do anything", "open these settings",
                 "take the suggestion", "take one word of it", "see another model's version", "ask for one now",
                 "circle something and ask", "ask about this note", "see what the ai gets"], ai: true,
                why: "A key that clashes with a person's habits or another tool has to be movable."),

        // Writing
        setting("writing.on", .writing, "Suggest as I write",
                ["autocomplete", "ghost", "faded", "suggestions", "copilot", "off"], ai: false,
                why: "Suggestions send the page to a model, so one switch must stop them."),
        setting("writing.atSentenceEnd", .writing, "At the end of a sentence",
                ["suggest", "when", "full stop", "period"], ai: true,
                why: "Some people want an offer between sentences and silence inside them."),
        setting("writing.midSentence", .writing, "When I stop partway through one",
                ["suggest", "when", "middle", "sentence"], ai: true,
                why: "Help inside a sentence is useful to some and an interruption to others."),
        setting("writing.onEmptyLine", .writing, "On an empty line",
                ["suggest", "when", "blank", "paragraph", "start"], ai: true,
                why: "Starting paragraphs steers the writing most, so it is off until asked for."),
        setting("writing.onlyWhenAsked", .writing, "Only when I press the suggest key",
                ["manual", "suggest", "when", "ask", "quiet"], ai: true,
                why: "Some people want help on demand and an otherwise still page."),
        setting("writing.waitMS", .writing, "Wait this long first",
                ["delay", "pause", "seconds", "speed", "slower", "faster"], ai: true,
                why: "The right pause depends on how fast a person types."),
        setting("writing.quietAfterPasses", .writing, "Go quiet after I pass on",
                ["ignore", "reject", "stop", "in a row", "quiet"], ai: true,
                why: "Repeated unwanted offers are noise, and patience differs by person."),
        setting("writing.length", .writing, "How much",
                ["length", "words", "sentence", "paragraph", "longer", "shorter"], ai: true,
                why: "Longer offers save more typing and take over more of the voice."),
        setting("writing.models", .writing, "Models, in order",
                ["model", "suggest", "second", "compare"], ai: false,
                why: "Models write differently, and each one listed may be sent the page."),
        setting("writing.askOthers", .writing, "Ask the other models",
                ["every time", "when pressed", "second", "tokens"], ai: false,
                why: "Asking every model each time is quicker to flip through and uses several times the tokens."),
        setting("writing.instructions", .writing, "What it's told",
                ["prompt", "instructions", "voice", "tone", "original"], ai: false,
                why: "The person can read and correct exactly what the model is asked to do."),
        // Set with the one above, and never shown by itself.
        setting("writing.toldInFull", .writing, "Your own text replaces the original",
                ["original", "replace"], ai: false,
                why: "Text saved while it was added to the original keeps that meaning."),
        setting("writing.roomTokens", .writing, "Room for your own writing",
                ["samples", "context", "tokens", "examples"], ai: false,
                why: "More samples sound more like the person, and cost tokens and time."),
        setting("writing.learnFrom", .writing, "Learn how I write from",
                ["samples", "style", "tags", "voice"], ai: false,
                why: "Only the person knows which of their pages sound like them."),
        setting("writing.neverFrom", .writing, "Never learn from",
                ["private", "exclude", "tags", "privacy", "style"], ai: false,
                why: "Some writing must never be used as a sample."),

        // Models
        setting("models.jobs", .models, "Which model does what",
                ["model", "thinking", "job", "fallback", "tokens", "suggest", "fill in", "ask my notes",
                 "read pictures", "find by meaning", "notes that keep themselves current"], ai: false,
                why: "Jobs differ in how much speed, care and cost they deserve, and each carries its own token cap."),
        setting("aiModel", .models, "Model for AI actions",
                ["model", "default", "rewrite", "summarize"], ai: false,
                why: "The router offers many models and the one used today must be replaceable."),
        setting("aiBaseURL", .models, "Where models are reached",
                ["router", "endpoint", "server", "address", "url"], ai: false,
                why: "Everything sent to a model goes to this address, so the person picks it."),

        // Knowledge
        setting("obsidianVaultPath", .knowledge, "Older Obsidian folder",
                ["vault", "obsidian", "linked"], ai: false,
                why: "Older versions saved one Obsidian folder here, and it is read once to link that vault."),

        // Refresh
        setting("refresh.jobs", .refresh, "What refreshes, and when",
                ["timer", "schedule", "sync", "update", "nightly", "background", "plugged in"], ai: false,
                why: "Work on a timer costs tokens unseen, so its schedule and cap belong to the person."),

        // Usage
        setting("usage.dailyLimit", .usage, "Daily limit",
                ["tokens", "budget", "cost", "cap", "maximum"], ai: false,
                why: "A ceiling keeps a mistake or a busy day from becoming a large bill."),
        setting("usage.askOver", .usage, "Ask me before any one job over",
                ["tokens", "confirm", "large", "expensive", "cost"], ai: false,
                why: "One very large job deserves a yes before it spends."),
        setting("usage.atLimit", .usage, "At the daily limit",
                ["pause", "stop", "warn", "background", "tokens"], ai: false,
                why: "Some people would rather stop everything, and others only want to be told."),
        setting("usage.paused", .usage, "Pause all of it",
                ["pause", "stop", "halt", "tokens", "ai"], ai: false,
                why: "A pause holds every job until the person switches it off again."),

        // AIs
        setting("ais.known", .ais, "Which AIs, and what they may do",
                ["access", "permission", "allow", "allowed", "claude", "claude-code", "codex", "read", "suggest", "write", "agent", "trust"], ai: false,
                why: "Each AI gets only the access the person gave it."),
        setting("ais.trustedEditsSaveRightAway", .ais, "Save a writing AI's changes right away",
                ["save", "undo", "hold", "keep", "trusted", "edits"], ai: false,
                why: "Saving at once is faster and holding is safer, and only the person can weigh that."),
        setting("ais.noAIEverSees", .ais, "No AI ever sees",
                ["private", "privacy", "hide", "tags", "secret"], ai: false,
                why: "Some notes must stay out of every AI's reach, whatever else is allowed."),
    ]
}
