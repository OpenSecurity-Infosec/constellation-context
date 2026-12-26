import Foundation

/// Which job a model call is for. Every call names one, so usage can be
/// counted by job. `isBackground` marks work nobody is waiting on; those
/// pause first at the meter limit (card M2).
public enum ModelJob: String, Codable, CaseIterable, Sendable {
    case suggest, fillIn, livingNote, ask, read, embed, voice, summarize
    /// Added with the canvas boards: pull a paragraph longer or shorter
    /// (26), a lens over a passage (25), one thing dropped on another
    /// (27), the rest of a thing done twice (28), a run on a copy (31),
    /// cards beside you on a call (32), and learning how you write.
    /// Circling something and asking (15) is `ask`, with a picture.
    case stretch, lens, drop, offer, goBig, onCall, style

    public var isBackground: Bool {
        switch self {
        case .suggest, .fillIn, .ask, .read, .stretch, .lens, .drop, .goBig: false
        case .livingNote, .embed, .voice, .summarize, .offer, .onCall, .style: true
        }
    }
}

/// Token counts for one call. `cached` is part of `input`; `thinking`
/// is part of `output`. `costMicros` is nil when the router gives no
/// price -- never 0 for "unknown". `estimated` is true when the counts
/// come from the 1-token-per-4-characters estimate instead of the
/// endpoint.
public struct TokenUse: Equatable, Sendable {
    public var input = 0
    public var cached = 0
    public var output = 0
    public var thinking = 0
    public var costMicros: Int?
    public var estimated = false

    public init(
        input: Int = 0, cached: Int = 0, output: Int = 0, thinking: Int = 0,
        costMicros: Int? = nil, estimated: Bool = false
    ) {
        self.input = max(0, input)
        self.output = max(0, output)
        self.cached = self.input > 0 ? min(max(0, cached), self.input) : max(0, cached)
        self.thinking = self.output > 0 ? min(max(0, thinking), self.output) : max(0, thinking)
        self.costMicros = costMicros.map { max(0, $0) }
        self.estimated = estimated
    }

    public var total: Int { input + output }
}

extension TokenUse {
    /// Upper bound accepted from a usage object. Anything larger is
    /// treated as absent rather than trusted or clamped.
    static let maxPlausibleTokens = 100_000_000

    /// Reads an OpenAI-style usage object. Every field may be missing,
    /// wrong-typed, negative, huge or non-finite; such fields are
    /// ignored. Returns nil unless both input and output carry a
    /// usable count: a half-known usage would under-report one side
    /// while looking exact, so the caller estimates both instead.
    init?(json: [String: Any]) {
        guard let input = Self.count(json["prompt_tokens"]) ?? Self.count(json["input_tokens"]),
              let output = Self.count(json["completion_tokens"]) ?? Self.count(json["output_tokens"])
        else { return nil }
        var cached = 0
        if let details = json["prompt_tokens_details"] as? [String: Any],
           let value = Self.count(details["cached_tokens"]) {
            cached = value
        } else if let value = Self.count(json["cached_tokens"]) {
            cached = value
        }
        var thinking = 0
        if let details = json["completion_tokens_details"] as? [String: Any],
           let value = Self.count(details["reasoning_tokens"]) {
            thinking = value
        }
        var cost: Int?
        if let dollars = Self.nonNegativeFinite(json["cost"]) ?? Self.nonNegativeFinite(json["total_cost"]) {
            // Dollars in, millionths out. The finite cap on `dollars`
            // keeps the product far from Int overflow.
            cost = Int((dollars * 1_000_000).rounded())
        }
        self.init(input: input, cached: cached, output: output, thinking: thinking, costMicros: cost)
    }

    /// A usable token count from a JSON value, or nil. Booleans,
    /// strings, null, negatives, non-finite and huge numbers are not
    /// usable counts.
    static func count(_ value: Any?) -> Int? {
        guard let number = finiteNumber(value), number >= 0, number <= Double(maxPlausibleTokens) else { return nil }
        return Int(number)
    }

    static func nonNegativeFinite(_ value: Any?) -> Double? {
        guard let number = finiteNumber(value), number >= 0, number <= 1_000_000_000 else { return nil }
        return number
    }

    static func finiteNumber(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull), let number = value as? NSNumber else { return nil }
        // JSONSerialization wraps booleans in NSNumber too (objCType "c");
        // a boolean is not a count.
        if String(cString: number.objCType) == "c" { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }
}

/// English-text estimate: one token per 4 characters, rounded up.
/// A call that reached the transport never reports 0, except a call
/// the server clearly did not run (`notRun`).
extension TokenUse {
    /// Zero tokens, marked estimated, for a call the server clearly
    /// did not run (a rejecting status or an unreachable host). Such
    /// a call must not eat the daily limit.
    static let notRun = TokenUse(estimated: true)

    static func estimated(inputText: String, outputText: String) -> TokenUse {
        let inputTokens = (inputText.count + 3) / 4
        let outputTokens = (outputText.count + 3) / 4
        var use = TokenUse(input: inputTokens, output: outputTokens, estimated: true)
        if use.total == 0 { use.input = 1 }
        return use
    }

    /// The use to store when a call ends without known counts (a
    /// non-streaming timeout or cancellation): the full estimate
    /// that was reserved for it -- prompt estimate plus the output
    /// allowance -- split the same way, marked estimated. Storing
    /// only the prompt would store 0 output, and repeated timeouts
    /// would slip past any limit.
    static func estimatedReserved(promptText: String, estimate: Int) -> TokenUse {
        let prompt = (promptText.count + 3) / 4
        let input = min(prompt, max(estimate, 0))
        var use = TokenUse(input: input, output: max(0, estimate - input), estimated: true)
        if use.total == 0 { use.input = 1 }
        return use
    }
}

/// A model name as it may be shown and stored: control characters
/// removed, ends trimmed, at most 200 characters. Server-supplied
/// names are untrusted text; they land in usage rows, the by-model
/// table and (later) a screen.
func cleanedModelName(_ raw: String) -> String {
    // Drop C0/C1 controls, DEL, and bidi controls (marks, embeddings,
    // overrides and isolates) that can disguise a name on screen.
    let scalars = raw.unicodeScalars.filter { scalar in
        let value = scalar.value
        if value < 0x20 || (0x7F...0x9F).contains(value) { return false }
        if value == 0x061C || value == 0x200E || value == 0x200F { return false }
        if (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value) { return false }
        return true
    }
    let trimmed = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
    // Cap by UTF-8 bytes (200), never splitting a scalar.
    var result = ""
    var bytes = 0
    for scalar in trimmed.unicodeScalars {
        let width = String(scalar).utf8.count
        if bytes + width > 200 { break }
        result.unicodeScalars.append(scalar)
        bytes += width
    }
    return result
}

/// One completed model reply: its text, the serving model, and what
/// the call used.
public struct ModelReply: Equatable, Sendable {
    public var text: String
    public var model: String
    public var use: TokenUse
    /// Identifies this one call in the usage store, so a later outcome
    /// (a suggestion taken or passed, card Z2) can be recorded against it.
    public var callID: UUID
    /// The note this call was about, when the caller has a UUID id for
    /// it. Vault notes are named by path (see the sprint contracts), and
    /// a path can hold a title, so it is never carried here: only a
    /// `UUID` is accepted and callers with only a path pass nil.
    public var noteID: UUID?

    public init(text: String, model: String, use: TokenUse, callID: UUID = UUID(), noteID: UUID? = nil) {
        self.text = text
        self.model = cleanedModelName(model)
        self.use = use
        self.callID = callID
        self.noteID = noteID
    }
}

/// How a call that reached the transport ended.
public enum ModelOutcome: String, Equatable, Sendable {
    case completed, failed, cancelled
}

/// One sink row in memory: job, model, token use and outcome. Card M2
/// stores these in SQLite. No note text ever rides along.
public struct UsageRecord: Equatable, Sendable {
    public var job: ModelJob
    public var model: String
    public var use: TokenUse
    public var outcome: ModelOutcome
    /// The id of the call that produced this record; the gate receives
    /// the same id before the call runs so a budget reservation can be
    /// settled against exactly this record (card M2).
    public var callID: UUID
    /// UUID note id when the caller has one; see `ModelReply.noteID`.
    public var noteID: UUID?

    public init(job: ModelJob, model: String, use: TokenUse, outcome: ModelOutcome, callID: UUID = UUID(), noteID: UUID? = nil) {
        self.job = job
        self.model = cleanedModelName(model)
        self.use = use
        self.outcome = outcome
        self.callID = callID
        self.noteID = noteID
    }
}

/// Called exactly once per request that reached the transport.
/// Requests refused by the gate (or rejected before the transport,
/// such as a missing key) produce no record.
public typealias UsageSink = @Sendable (UsageRecord) -> Void

/// Runs before the transport on every call and may refuse it by
/// throwing (for example `ModelError.gateRefused`). Card M2 puts the
/// meter gate here. `estimatedTokens` is the prompt estimate plus the
/// output cap when one is set, for reserving budget. `callID` is the
/// id the client will put on this call's `UsageRecord` and
/// `ModelReply`, generated before the gate runs; the gate can key a
/// reservation on it and settle that reservation when the matching
/// record reaches the sink. A nil gate does nothing. When the gate
/// passes it may return a release closure (for example to give back a
/// reservation); the client calls that closure exactly once for every
/// passed gate, after the usage sink when a record exists. Returning
/// nil means nothing to release.
public typealias ModelGate = @Sendable (_ job: ModelJob, _ model: String, _ estimatedTokens: Int, _ callID: UUID) async throws -> (@Sendable () -> Void)?

/// One event from a streaming completion: text so far as deltas, then
/// exactly one completed reply carrying the final usage.
public enum ModelStreamEvent: Equatable, Sendable {
    case delta(String)
    case completed(ModelReply)
}
