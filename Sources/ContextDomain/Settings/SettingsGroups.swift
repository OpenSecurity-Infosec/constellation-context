import Foundation

// The groups inside `ContextSettings`. Property defaults here are the only
// place a default is written.

// MARK: - General

public enum NotesTaken: String, Codable, CaseIterable, Sendable {
    /// An AI may add below the user's own lines after a call.
    case fillInUnder
    /// The user's lines stay alone; anything else is shown beside them.
    case besideMine
    case neverAdd
}

public struct GeneralSettings: SettingsGroup {
    /// Fades the app's own controls. The three window buttons always stay.
    public var hideControls = true
    public var vimMode = false
    /// The line you type on stays at one height while you write.
    public var typewriterScroll = false
    /// Misspelled words are underlined as you type.
    public var spelling = true
    /// The color theme. An unknown name in the file reads as navy and is kept.
    public var theme = ColorTheme.navy
    /// Name of the pad a new note lands in.
    public var newNotesOpenIn = "Scratch"
    public var notesTaken = NotesTaken.fillInUnder
    /// Changed keys only, by `KeyAction` name. "Reset all keys" empties it.
    /// The key that opens Context from anywhere is `hotKeyCode`.
    public var keys = SettingsMap<String>()
    public var leftovers = SettingsLeftovers()

    public init() {}

    public func key(for action: KeyAction) -> String { keys[action.rawValue] ?? action.defaultKey }

    public static let fields: [SettingsField<Self>] = [
        .value("hideControls", \.hideControls),
        .value("vimMode", \.vimMode),
        .value("typewriterScroll", \.typewriterScroll),
        .value("spelling", \.spelling),
        .value("theme", \.theme),
        .value("newNotesOpenIn", \.newNotesOpenIn, valid: { !$0.isEmpty }),
        .value("notesTaken", \.notesTaken),
        .value("keys", \.keys),
    ]
}

/// Keys the user can change. Written as names joined by `+`.
public enum KeyAction: String, CaseIterable, Sendable {
    case findOrDo, openSettings
    case takeSuggestion, takeOneWord, nextModel, suggestNow
    case circleAndAsk, askHere, handLineToAI, stopEveryAI, whatTheAIReads

    public var defaultKey: String {
        switch self {
        case .findOrDo: "command+k"
        case .openSettings: "command+,"
        case .takeSuggestion: "tab"
        case .takeOneWord: "option+right"
        case .nextModel: "control+tab"
        case .suggestNow: "option+\\"
        case .circleAndAsk: "command+shift+a"
        case .askHere: "command+j"
        case .handLineToAI: "command+return"
        case .stopEveryAI: "command+."
        case .whatTheAIReads: "option+command+i"
        }
    }
}

// MARK: - Writing

public enum SuggestLength: String, Codable, CaseIterable, Sendable { case words, sentence, paragraph }
/// When the second and later models are asked.
public enum AskOthers: String, Codable, CaseIterable, Sendable { case whenPressed, everyTime }

public struct WritingSettings: SettingsGroup {
    public var on = true
    public var atSentenceEnd = true
    public var midSentence = true
    public var onEmptyLine = false
    public var onlyWhenAsked = false
    public var waitMS = 700
    public var quietAfterPasses = 4
    public var length = SuggestLength.sentence
    /// In Control-Tab order.
    public var models = [ModelID.ember, ModelID.opus, ModelID.terra]
    /// Undecided by the owner: change the default here and nowhere else.
    public var askOthers = AskOthers.whenPressed
    /// What the writer is told. Nil means the built-in text.
    public var instructions: String? = nil
    /// Whether `instructions` stand in place of the built-in text. False for
    /// what was saved while they were still added to it: that keeps its
    /// meaning until it is edited.
    public var toldInFull = false
    public var roomTokens = 4_000
    public var learnFrom = ["#report", "#blog"]
    /// Text an AI wrote is never learned from, whatever this says.
    public var neverFrom = ["#private"]
    public var leftovers = SettingsLeftovers()

    public init() {}

    public static let fields: [SettingsField<Self>] = [
        .value("on", \.on),
        .value("atSentenceEnd", \.atSentenceEnd),
        .value("midSentence", \.midSentence),
        .value("onEmptyLine", \.onEmptyLine),
        .value("onlyWhenAsked", \.onlyWhenAsked),
        .value("waitMS", \.waitMS, valid: { $0 >= 0 }),
        .value("quietAfterPasses", \.quietAfterPasses, valid: { $0 >= 0 }),
        .value("length", \.length),
        .value("models", \.models),
        .value("askOthers", \.askOthers),
        .optional("instructions", \.instructions),
        .value("toldInFull", \.toldInFull),
        .value("roomTokens", \.roomTokens, valid: { $0 >= 0 }),
        .value("learnFrom", \.learnFrom),
        .value("neverFrom", \.neverFrom, repair: { keepingReadableTags($0, and: Self().neverFrom) }),
    ]
}

/// A damaged privacy list must not shrink: keep every tag that can be read,
/// and the default ones.
func keepingReadableTags(_ raw: JSONValue, and defaults: [String]) -> [String]? {
    guard raw != .string(SettingsLeftovers.lostMark) else { return nil }
    let items: [JSONValue]
    switch raw {
    case .array(let list): items = list
    case .string: items = [raw]
    default: return nil
    }
    let tags = items.compactMap { if case .string(let tag) = $0 { tag } else { nil } }
    return tags + defaults.filter { !tags.contains($0) }
}

// MARK: - Models

/// Default model ids, as the router names them. `sonnet` and `embed` come from
/// the design and have not been confirmed against the router.
enum ModelID {
    static let ember = "muse-ember-1.1"
    static let opus = "claude-opus-5-6"
    static let sonnet = "claude-sonnet-5-6"
    static let terra = "gpt-6.1-terra"
    static let embed = "embed-small"
}

public enum Thinking: String, Codable, CaseIterable, Sendable { case instant, low, medium, high }

/// What the user chose for one job. Nil means the job's own default.
public struct ModelChoice: SettingsGroup {
    public var model: String?
    public var thinking: Thinking?
    /// Tried once if the first model can't answer. Empty means none.
    public var fallback: String?
    /// The most tokens one run may use.
    public var maxTokens: Int?
    public var leftovers = SettingsLeftovers()

    public init() {}
    public init(model: String? = nil, thinking: Thinking? = nil, fallback: String? = nil, maxTokens: Int? = nil) {
        self.model = model
        self.thinking = thinking
        self.fallback = fallback
        self.maxTokens = maxTokens
    }

    public static let fields: [SettingsField<Self>] = [
        .optional("model", \.model, valid: { !$0.isEmpty }),
        .optional("thinking", \.thinking),
        .optional("fallback", \.fallback),
        .optional("maxTokens", \.maxTokens, valid: { $0 >= 0 }),
    ]
}

/// A job's choices with every gap filled in.
public struct ResolvedModel: Equatable, Sendable {
    public var model: String
    public var thinking: Thinking
    public var fallback: String?
    public var maxTokens: Int
}

public struct ModelsSettings: SettingsGroup {
    /// Changed jobs only. Names are the raw values of `ModelJob` in ContextAI,
    /// kept as text so this module does not depend on that one.
    public var jobs = SettingsMap<ModelChoice>()
    public var leftovers = SettingsLeftovers()

    public init() {}

    public static let defaultJobs: [String: ResolvedModel] = [
        "suggest": .init(model: ModelID.ember, thinking: .instant, maxTokens: 30_000),
        "fillIn": .init(model: ModelID.opus, thinking: .low, maxTokens: 30_000),
        "livingNote": .init(model: ModelID.sonnet, thinking: .low, fallback: ModelID.opus, maxTokens: 30_000),
        "ask": .init(model: ModelID.opus, thinking: .medium, maxTokens: 30_000),
        "read": .init(model: ModelID.opus, thinking: .low, maxTokens: 30_000),
        "embed": .init(model: ModelID.embed, thinking: .instant, maxTokens: 30_000),
        "voice": .init(model: ModelID.sonnet, thinking: .low, maxTokens: 30_000),
        "summarize": .init(model: ModelID.sonnet, thinking: .low, maxTokens: 30_000),
        "stretch": .init(model: ModelID.sonnet, thinking: .low, maxTokens: 30_000),
        "lens": .init(model: ModelID.sonnet, thinking: .low, maxTokens: 30_000),
        "drop": .init(model: ModelID.opus, thinking: .low, maxTokens: 30_000),
        "offer": .init(model: ModelID.ember, thinking: .instant, maxTokens: 30_000),
        "goBig": .init(model: ModelID.opus, thinking: .medium, maxTokens: 30_000),
        "onCall": .init(model: ModelID.ember, thinking: .instant, maxTokens: 30_000),
        "style": .init(model: ModelID.sonnet, thinking: .low, maxTokens: 30_000),
    ]

    /// Nil for a job with neither a default nor a chosen model.
    public func resolved(_ job: String) -> ResolvedModel? {
        let choice = jobs[job]
        let base = Self.defaultJobs[job]
        guard let model = choice?.model ?? base?.model else { return nil }
        let fallback = choice?.fallback ?? base?.fallback
        return ResolvedModel(
            model: model,
            thinking: choice?.thinking ?? base?.thinking ?? .low,
            fallback: fallback?.isEmpty == true ? nil : fallback,
            maxTokens: choice?.maxTokens ?? base?.maxTokens ?? 30_000
        )
    }

    public static let fields: [SettingsField<Self>] = [.value("jobs", \.jobs)]
}

// MARK: - Usage

public enum AtLimit: String, Codable, CaseIterable, Sendable { case pauseBackground, pauseAll, warnOnly }

/// Limits on the tokens Context itself uses.
public struct UsageRules: SettingsGroup {
    /// The largest limit either number may hold. A saved or typed
    /// value past this (for example `Int.max`) is clamped to it, and
    /// a negative one to 0, rather than crashing the arithmetic
    /// that shows or enforces it -- and rather than losing the
    /// neighbouring settings in the same file.
    public static let tokenLimitCeiling = 1_000_000_000

    /// Tokens a day.
    public var dailyLimit = 250_000 {
        didSet { dailyLimit = min(max(dailyLimit, 0), Self.tokenLimitCeiling) }
    }
    /// Ask before one job estimated above this many tokens.
    public var askOver = 100_000 {
        didSet { askOver = min(max(askOver, 0), Self.tokenLimitCeiling) }
    }
    public var atLimit = AtLimit.pauseBackground
    /// "Pause all of it": while on, no job runs and nobody is asked.
    public var paused = false
    public var leftovers = SettingsLeftovers()

    public init() {}

    /// Both token limits clamped to `0...tokenLimitCeiling`; every
    /// other field, and the leftovers, unchanged.
    public func clamped() -> UsageRules {
        var copy = self
        copy.dailyLimit = dailyLimit
        copy.askOver = askOver
        return copy
    }

    public static let fields: [SettingsField<Self>] = [
        // No `valid:` range here: an out-of-range number is clamped
        // by the property observers above when it is read in, which
        // keeps the rest of the file. `repair:` rescues a number too
        // large for `Int` to decode at all, clamping it the same way.
        .value("dailyLimit", \.dailyLimit, repair: { clampedTokenLimit($0) }),
        .value("askOver", \.askOver, repair: { clampedTokenLimit($0) }),
        .value("atLimit", \.atLimit),
        .value("paused", \.paused),
    ]
}

/// A JSON number clamped into `0...UsageRules.tokenLimitCeiling`, or
/// nil for anything that is not a number.
private func clampedTokenLimit(_ raw: JSONValue) -> Int? {
    let value: Double
    switch raw {
    case .int(let v): value = Double(v)
    case .uint(let v): value = min(Double(v), Double(UsageRules.tokenLimitCeiling))
    case .decimal(let v): value = Double(truncating: v as NSNumber)
    case .double(let v): value = v
    default: return nil
    }
    guard value.isFinite else { return nil }
    return Int(min(max(value.rounded(), 0), Double(UsageRules.tokenLimitCeiling)))
}

// MARK: - Refresh

/// When a job runs. Saved as `{"kind": "daily", "hour": 7, "weekdaysOnly": true}`.
public enum RefreshWhen: Codable, Equatable, Sendable {
    case every(minutes: Int)
    case daily(hour: Int, weekdaysOnly: Bool)
    /// `weekday` is 1 for Sunday through 7, as in `Calendar`.
    case weekly(weekday: Int, hour: Int)
    case afterQuiet(minutes: Int)
    case whenChanged

    private enum CodingKeys: String, CodingKey { case kind, minutes, hour, weekday, weekdaysOnly }

    /// An unknown kind or an impossible time throws, so the field falls back.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys, in range: ClosedRange<Int>) throws -> Int {
            let n = try c.decode(Int.self, forKey: key)
            guard range.contains(n) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "Out of range")
            }
            return n
        }
        switch try c.decode(String.self, forKey: .kind) {
        case "every": self = .every(minutes: try number(.minutes, in: 1...Int.max))
        case "daily":
            self = .daily(
                hour: try number(.hour, in: 0...23),
                weekdaysOnly: try c.decodeIfPresent(Bool.self, forKey: .weekdaysOnly) ?? false
            )
        case "weekly": self = .weekly(weekday: try number(.weekday, in: 1...7), hour: try number(.hour, in: 0...23))
        case "afterQuiet": self = .afterQuiet(minutes: try number(.minutes, in: 0...Int.max))
        case "whenChanged": self = .whenChanged
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown kind")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .every(let minutes):
            try c.encode("every", forKey: .kind)
            try c.encode(minutes, forKey: .minutes)
        case .daily(let hour, let weekdaysOnly):
            try c.encode("daily", forKey: .kind)
            try c.encode(hour, forKey: .hour)
            try c.encode(weekdaysOnly, forKey: .weekdaysOnly)
        case .weekly(let weekday, let hour):
            try c.encode("weekly", forKey: .kind)
            try c.encode(weekday, forKey: .weekday)
            try c.encode(hour, forKey: .hour)
        case .afterQuiet(let minutes):
            try c.encode("afterQuiet", forKey: .kind)
            try c.encode(minutes, forKey: .minutes)
        case .whenChanged:
            try c.encode("whenChanged", forKey: .kind)
        }
    }
}

/// What the user chose for one refresh job. Nil means the job's own default.
public struct RefreshChoice: SettingsGroup {
    public var paused: Bool?
    public var when: RefreshWhen?
    public var onlyIfChanged: Bool?
    public var onlyOnPower: Bool?
    /// 0 means it may run right after an edit.
    public var skipIfEditedWithinMinutes: Int?
    /// 0 means never shown as old.
    public var oldAfterHours: Int?
    /// The most tokens one run may use. The job's model may have a lower cap.
    public var maxTokens: Int?
    public var leftovers = SettingsLeftovers()

    public init() {}

    public static let fields: [SettingsField<Self>] = [
        .optional("paused", \.paused),
        .optional("when", \.when),
        .optional("onlyIfChanged", \.onlyIfChanged),
        .optional("onlyOnPower", \.onlyOnPower),
        .optional("skipIfEditedWithinMinutes", \.skipIfEditedWithinMinutes, valid: { $0 >= 0 }),
        .optional("oldAfterHours", \.oldAfterHours, valid: { $0 >= 0 }),
        .optional("maxTokens", \.maxTokens, valid: { $0 >= 0 }),
    ]
}

/// A refresh job's choices with every gap filled in.
public struct ResolvedRefresh: Equatable, Sendable {
    public var paused = false
    public var when = RefreshWhen.daily(hour: 7, weekdaysOnly: true)
    public var onlyIfChanged = true
    public var onlyOnPower = false
    public var skipIfEditedWithinMinutes = 60
    public var oldAfterHours = 48
    public var maxTokens = 30_000
}

/// The user's choices only. Fingerprints and last runs are in `RefreshLedger`,
/// and what wakes the jobs is the app's.
public struct RefreshSettings: SettingsGroup {
    /// Changed jobs only, by job id.
    public var jobs = SettingsMap<RefreshChoice>()
    public var leftovers = SettingsLeftovers()

    public init() {}

    /// Jobs Context brings itself. Any other id starts from `ResolvedRefresh()`.
    public static let defaultJobs: [String: ResolvedRefresh] = [
        "embed": .init(when: .daily(hour: 23, weekdaysOnly: false)),
        "summarize": .init(when: .afterQuiet(minutes: 10), skipIfEditedWithinMinutes: 0),
        // Off until the person turns it on: it sends what they wrote to a model.
        "voice": .init(paused: true, when: .weekly(weekday: 1, hour: 21), oldAfterHours: 336),
        "skills": .init(when: .whenChanged, skipIfEditedWithinMinutes: 0, oldAfterHours: 0, maxTokens: 0),
        "linkedNotes": .init(when: .every(minutes: 60), skipIfEditedWithinMinutes: 0, maxTokens: 0),
    ]

    public func resolved(_ job: String) -> ResolvedRefresh {
        var rule = Self.defaultJobs[job] ?? ResolvedRefresh()
        guard let choice = jobs[job] else { return rule }
        rule.paused = choice.paused ?? rule.paused
        rule.when = choice.when ?? rule.when
        rule.onlyIfChanged = choice.onlyIfChanged ?? rule.onlyIfChanged
        rule.onlyOnPower = choice.onlyOnPower ?? rule.onlyOnPower
        rule.skipIfEditedWithinMinutes = choice.skipIfEditedWithinMinutes ?? rule.skipIfEditedWithinMinutes
        rule.oldAfterHours = choice.oldAfterHours ?? rule.oldAfterHours
        rule.maxTokens = choice.maxTokens ?? rule.maxTokens
        return rule
    }

    public static let fields: [SettingsField<Self>] = [.value("jobs", \.jobs)]
}

// MARK: - AIs

public enum AILevel: String, Codable, CaseIterable, Sendable {
    case reads, suggests, writes

    /// What an AI gets before the user has said anything about it.
    public static let forNewAI = AILevel.reads
}

/// What one AI may do. An unreadable level drops to the new-AI level.
public struct AIAccess: SettingsGroup {
    public var may = AILevel.forNewAI
    public var leftovers = SettingsLeftovers()

    public init() {}
    public init(may: AILevel) { self.may = may }

    public static let fields: [SettingsField<Self>] = [.value("may", \.may)]
}

/// The answer to "what may this AI do?". Levels per folder and per pack
/// belong here once they exist.
public struct AIGrant: Equatable, Sendable {
    public var level: AILevel
    /// False: an edit waits until the person keeps it.
    public var savesRightAway = false
}

public struct AIsSettings: SettingsGroup {
    /// AIs the user has decided about, by id.
    public var known = SettingsMap<AIAccess>()
    /// Tags (`#client`) and folders of the vault (`Clients/`) no AI ever sees.
    /// `HiddenFromAIs` in ContextVault reads the lines and enforces them.
    /// `#private` always counts, whether it is listed or not.
    public var noAIEverSees = ["#private"] {
        didSet {
            // The person's new list takes the place of one nobody could read.
            leftovers.unread["noAIEverSees"] = nil
            leftovers.lost.remove("noAIEverSees")
            leftovers.present.insert("noAIEverSees")
        }
    }
    /// True: an edit by an AI that `writes` saves at once, with one undo.
    /// False: it waits until the user keeps it.
    /// Undecided by the owner: change the default here and nowhere else.
    public var trustedEditsSaveRightAway = true {
        didSet {
            // The person just chose this value, so an unreadable one in
            // the file (whose stand-in may be the same value) no longer
            // stands: the choice is written as itself on the next save.
            leftovers.unread["trustedEditsSaveRightAway"] = nil
            leftovers.present.insert("trustedEditsSaveRightAway")
        }
    }
    public var leftovers = SettingsLeftovers()

    public init() {}

    /// What `grant(for:)` actually does with the trusted switch: an
    /// unreadable saved value is read as "hold it", whatever the
    /// stand-in the stored property carries.
    public var effectiveTrustedEditsSaveRightAway: Bool {
        trustedEditsSaveRightAway && leftovers.unread["trustedEditsSaveRightAway"] == nil
    }

    /// False when the saved list, or a part of it, can't be read. Then nobody
    /// knows what the person hid, and no AI gets anything.
    public var knowsWhatNoAISees: Bool {
        leftovers.unread["noAIEverSees"] == nil && !leftovers.lost.contains("noAIEverSees")
    }

    /// The list as one value with all that is known about it, to put it back
    /// exactly as it was.
    public struct SavedList: Equatable, Sendable {
        public let lines: [String]
        fileprivate let unread: SettingsLeftovers.Unread?
        fileprivate let isLost: Bool
    }

    public var savedList: SavedList {
        get {
            SavedList(lines: noAIEverSees, unread: leftovers.unread["noAIEverSees"], isLost: leftovers.lost.contains("noAIEverSees"))
        }
        set {
            noAIEverSees = newValue.lines
            leftovers.unread["noAIEverSees"] = newValue.unread
            if newValue.isLost { leftovers.lost.insert("noAIEverSees") }
        }
    }

    /// Nobody can say any more which lines are the person's, so no AI gets
    /// anything until they choose. The lines that are known, and `more`, stay
    /// in view and in the file: a null at the end of the list, unreadable on
    /// purpose, keeps it from passing for a chosen one.
    public mutating func holdNoAIListInDoubt(adding more: [String] = []) {
        var lines: [String] = []
        for line in more + noAIEverSees + Self().noAIEverSees where !lines.contains(line) { lines.append(line) }
        noAIEverSees = lines
        leftovers.unread["noAIEverSees"] = .init(original: .array(lines.map(JSONValue.string) + [.null]), standIn: .array(lines.map(JSONValue.string)))
    }

    /// For settings that were there and couldn't be read: the default list
    /// would quietly show AIs what the person had hidden.
    static var afterDamage: AIsSettings {
        var ais = AIsSettings()
        ais.leftovers.lost = ["noAIEverSees"]
        return ais
    }

    public func level(of ai: String) -> AILevel { known[ai]?.may ?? .forNewAI }

    /// What an AI may do right now, for code that acts on its behalf. Nil is
    /// an AI that didn't say its name.
    ///
    /// A key this version doesn't know may narrow the level, to some folders
    /// for example, so an AI it stands beside only reads.
    public func grant(for ai: String?) -> AIGrant {
        guard let ai, let access = known[ai], leftovers.unknown.isEmpty, access.leftovers == SettingsLeftovers()
        else { return AIGrant(level: .forNewAI) }
        // Read as "hold it" when it can't be read.
        let trusted = effectiveTrustedEditsSaveRightAway
        return AIGrant(level: access.may, savesRightAway: access.may == .writes && trusted)
    }

    public static let fields: [SettingsField<Self>] = [
        .value("known", \.known),
        .value("noAIEverSees", \.noAIEverSees, repair: { keepingReadableTags($0, and: Self().noAIEverSees) }),
        .value("trustedEditsSaveRightAway", \.trustedEditsSaveRightAway),
    ]
}
