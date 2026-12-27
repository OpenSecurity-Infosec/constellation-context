import ContextAI
import ContextDomain

/// What Settings → Writing says, as the suggester wants it. Pure: nothing
/// here reads the disk or the Keychain.
enum WriterSettingsMap {
    /// How many characters one suggestion may run to, by the "How much" row.
    static func characters(for length: SuggestLength) -> Int {
        switch length {
        case .words: 40
        case .sentence: 120
        case .paragraph: 400
        }
    }

    /// `effort` is the thinking level that is really sent, nil for none. What a
    /// model thinks counts as output and takes time, so with the usual limits
    /// its suggestion would come back empty or too late.
    static func suggest(from writing: WritingSettings, effort: String? = nil) -> SuggestSettings {
        var s = SuggestSettings()
        s.isEnabled = writing.on
        // "Only when I press the suggest key" turns every moment off: the
        // key itself skips the moments (Suggester.askByHand).
        s.atSentenceEnd = writing.atSentenceEnd && !writing.onlyWhenAsked
        s.midSentence = writing.midSentence && !writing.onlyWhenAsked
        s.onEmptyLine = writing.onEmptyLine && !writing.onlyWhenAsked
        s.waitMilliseconds = max(0, writing.waitMS)
        s.quietAfter = max(0, writing.quietAfterPasses)
        s.maxOfferCharacters = characters(for: writing.length)
        // The page share of the budget, one UTF-16 unit for each token asked for.
        s.pageLimit = max(500, writing.roomTokens)
        s.asksEveryModel = writing.askOthers == .everyTime
        switch effort.flatMap(Thinking.init(rawValue:)) {
        case .low: (s.thinkingTokens, s.answerWithinMilliseconds) = (1_000, 5_000)
        case .medium: (s.thinkingTokens, s.answerWithinMilliseconds) = (3_000, 10_000)
        case .high: (s.thinkingTokens, s.answerWithinMilliseconds) = (8_000, 20_000)
        case .instant, nil: break
        }
        return s
    }

    /// The first part of every request: what the person told it, in place of
    /// the original.
    static func parts(from writing: WritingSettings) -> SuggestParts {
        var parts = SuggestParts()
        parts.told = told(writing) ?? ""
        parts.roomTokens = rules(from: writing).roomTokens
        return parts
    }

    /// What the person told it. What they saved while it was still added to the
    /// original stands with the original, so it says what it said then.
    static func told(_ writing: WritingSettings) -> String? {
        guard let text = writing.instructions, text.contains(where: { !$0.isWhitespace }) else { return nil }
        return writing.toldInFull ? text : SuggestParts.original + "\n\n" + text
    }

    /// How what goes along is chosen.
    static func rules(from writing: WritingSettings) -> PartsRules {
        var rules = PartsRules()
        rules.told = told(writing) ?? ""
        rules.learnFrom = writing.learnFrom
        rules.neverFrom = writing.neverFrom
        rules.roomTokens = min(max(roomTokens.lowerBound, writing.roomTokens), roomTokens.upperBound)
        return rules
    }

    /// "Room for your own writing", from the least that holds one passage to
    /// what still answers in time.
    static let roomTokens = 1_000...10_000

    /// Whether the writer runs. Off until the switch is on and there is a key
    /// to ask with: nothing is sent without one, so without it nothing shows.
    static func isOn(_ writing: WritingSettings, hasKey: Bool) -> Bool { writing.on && hasKey }

    /// The model ids in ⌃⇥ order. A model typed in Settings → AI pins every
    /// job to it, so then there is one.
    static func models(_ writing: WritingSettings, pinned: String?) -> [String] {
        if let pinned, !pinned.isEmpty { return [pinned] }
        var seen = Set<String>()
        let list = writing.models.filter { !$0.isEmpty && seen.insert($0).inserted }
        return list.isEmpty ? [ModelConfig.defaultModel] : list
    }

    /// A model's name as the board writes it.
    static func displayName(_ id: String) -> String {
        switch id {
        case "muse-ember-1.1": "Muse Ember 1.1"
        case "claude-opus-5-6": "Opus 5.6"
        case "claude-sonnet-5-6": "Sonnet 5.6"
        case "gpt-6.1-terra": "GPT 6.1 Terra"
        default: id
        }
    }
}
