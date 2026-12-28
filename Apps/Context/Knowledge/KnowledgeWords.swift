import ContextDomain
import ContextIndex
import ContextVault
import Foundation

/// What the Knowledge tab says of a source, in words.
enum KnowledgeWords {
    struct State: Equatable {
        let text: String
        let tint: ThemeToken
    }

    static func kind(_ vault: LinkedVault) -> String { vault.kind == .anytype ? "Anytype" : "Obsidian" }

    // MARK: - At the right of a row

    static func state(_ standing: AppIndex.Standing) -> State {
        switch standing {
        case .ready: State(text: "now", tint: .secondary)
        case .reading: State(text: "reading…", tint: .secondary)
        case .trouble: State(text: "no index", tint: .warn)
        }
    }

    static func state(_ vault: LinkedVault, _ card: SourceCard?, _ health: LinkedVaultsModel.Health?) -> State {
        if vault.isPaused == true { return State(text: "paused", tint: .secondary) }
        return switch health {
        case .ready: State(text: card?.isInContext == true ? "now" : "ready", tint: .good)
        case .failed: State(text: "no answer", tint: .warn)
        case .slow: State(text: "slow", tint: .live)
        case .checking, nil: State(text: "checking…", tint: .secondary)
        }
    }

    // MARK: - Under its name

    static func detail(_ vault: LinkedVault, _ card: SourceCard?, _ health: LinkedVaultsModel.Health?, now: Date = Date()) -> String {
        let kind = kind(vault)
        if case .failed(let why)? = health { return "\(kind) · \(why)" }
        if card?.isInContext == true { return "\(kind) · in the Context vault" }
        if vault.onlyForTags == true, let tags = vault.tags, !tags.isEmpty { return "\(kind) · \(list(tags)) only" }
        guard case .ready(let count, let newest, _, _)? = health else { return kind }
        return "\(kind) · \(notes(count))" + (newest.map { ", newest from \(day($0, now))" } ?? "")
    }

    // MARK: - "Now"

    static func now(_ standing: AppIndex.Standing) -> String {
        switch standing {
        case .ready: "⌘K finds every change at once."
        case .reading: "Context is still reading it. Until then ⌘K finds only notes."
        case .trouble(let why): why + " Until then ⌘K finds only notes."
        }
    }

    static func now(_ vault: LinkedVault, _ card: SourceCard?, _ health: LinkedVaultsModel.Health?, now: Date = Date()) -> [String] {
        let lines = switch health {
        case .ready(let count, let newest, let at, let unread):
            [notes(count) + (newest.map { ", newest from \(day($0, now))" } ?? "") + ", asked at \(time(at))"]
                + (unread == 0 ? [] : [unread == 1 ? "One folder in it couldn’t be read." : "\(unread) folders in it couldn’t be read."])
        case .failed(let why): [why]
        case .slow: ["It hasn’t answered yet."]
        case .checking, nil: ["Asking it…"]
        }
        if vault.isPaused == true { return lines + ["Paused: ⌘K doesn’t ask it. Projects keep what is attached."] }
        if card?.isInContext == true { return lines + ["It is in the Context vault, so ⌘K finds its notes there already."] }
        return lines
    }

    // MARK: - "Try it"

    static func plan(ask: [SourceCard], skip: [SourceCard]) -> String {
        "It would ask: \(list(ask.map(\.name)))." + (skip.isEmpty ? "" : " It would skip: \(list(skip.map(\.name))).")
    }

    static func skipped(_ cards: [SourceCard]) -> String { "Not asked: \(list(cards.map(\.name)))." }

    /// `first` stands beside the name of the source, `trouble` under it.
    static func result(_ outcome: LinkedVaultsModel.Tried.Outcome) -> (result: String, first: String?, trouble: String?, isTrouble: Bool) {
        switch outcome {
        case .waiting: ("asking…", nil, nil, false)
        case .late: ("no answer yet", nil, nil, true)
        case .failed(let why): ("no answer", nil, why, true)
        case .found(let count, let isMore, let first, let unread, let took):
            (
                (count == 0 ? "nothing" : notes(count) + (isMore ? " or more" : "")) + " in \(seconds(took))", first,
                unread == 0 ? nil : unread == 1 ? "One note or folder couldn’t be read." : "\(unread) notes or folders couldn’t be read.",
                unread > 0
            )
        }
    }

    // MARK: - Parts

    private static func notes(_ count: Int) -> String { "\(count.formatted()) note\(count == 1 ? "" : "s")" }

    private static func list(_ names: [String]) -> String { names.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))) }

    private static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened).replacingOccurrences(of: "\u{202F}", with: " ")
    }

    private static func day(_ date: Date, _ now: Date) -> String {
        let word = DayNames(calendar: .current, now: now).word(of: date)
        return ["Today", "Yesterday"].contains(word) ? word.lowercased() : word
    }

    static func seconds(_ time: Duration) -> String {
        let seconds = Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18
        return seconds < 0.01 ? "under 0.01 s" : seconds.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "en_US"))) + " s"
    }
}
