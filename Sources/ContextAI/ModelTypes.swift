import Foundation

/// Which job a model call is for. Every call names one, so usage can be
/// counted by job. `isBackground` marks work nobody is waiting on; those
/// pause first at the meter limit (card M2).
public enum ModelJob: String, Codable, CaseIterable, Sendable {
    case suggest, fillIn, livingNote, ask, read, embed, voice, summarize

    public var isBackground: Bool {
        switch self {
        case .suggest, .fillIn, .ask, .read: false
        case .livingNote, .embed, .voice, .summarize: true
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
/// A call that reached the transport never reports 0.
extension TokenUse {
    static func estimated(inputText: String, outputText: String) -> TokenUse {
        let inputTokens = (inputText.count + 3) / 4
        let outputTokens = (outputText.count + 3) / 4
        var use = TokenUse(input: inputTokens, output: outputTokens, estimated: true)
        if use.total == 0 { use.input = 1 }
        return use
    }
}

/// One completed model reply: its text, the serving model, and what
/// the call used.
public struct ModelReply: Equatable, Sendable {
    public var text: String
    public var model: String
    public var use: TokenUse

    public init(text: String, model: String, use: TokenUse) {
        self.text = text
        self.model = model
        self.use = use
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

    public init(job: ModelJob, model: String, use: TokenUse, outcome: ModelOutcome) {
        self.job = job
        self.model = model
        self.use = use
        self.outcome = outcome
    }
}

/// Called exactly once per request that reached the transport.
/// Requests refused by the gate (or rejected before the transport,
/// such as a missing key) produce no record.
public typealias UsageSink = @Sendable (UsageRecord) -> Void

/// Runs before the transport on every call and may refuse it by
/// throwing (for example `ModelError.gateRefused`). Card M2 puts the
/// meter gate here. `estimatedTokens` is the prompt estimate plus the
/// output cap when one is set, for reserving budget. A nil gate does
/// nothing.
public typealias ModelGate = @Sendable (_ job: ModelJob, _ model: String, _ estimatedTokens: Int) async throws -> Void

/// Rewrites JSON number tokens that overflow Double (for example
/// `1e999` in a usage object) to `0`, outside string literals only.
/// `JSONSerialization` rejects a whole document over one such
/// number; replaced, the document parses and the token guards in
/// `TokenUse` treat the value as absent.
enum JSONNumberSanitizer {
    static func sanitized(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = 0
        var inString = false
        var escaped = false
        while index < bytes.count {
            let byte = bytes[index]
            if inString {
                out.append(byte)
                if escaped {
                    escaped = false
                } else if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    inString = false
                }
                index += 1
                continue
            }
            if byte == 0x22 {
                inString = true
                out.append(byte)
                index += 1
                continue
            }
            if byte == 0x2D || (0x30...0x39).contains(byte) {
                var end = index + 1
                while end < bytes.count && ([0x2D, 0x2B, 0x2E, 0x65, 0x45].contains(bytes[end]) || (0x30...0x39).contains(bytes[end])) {
                    end += 1
                }
                let token = String(decoding: bytes[index..<end], as: UTF8.self)
                if let value = Double(token), value.isFinite {
                    out.append(contentsOf: bytes[index..<end])
                } else {
                    out.append(contentsOf: "0".utf8)
                }
                index = end
                continue
            }
            out.append(byte)
            index += 1
        }
        return Data(out)
    }
}

/// One event from a streaming completion: text so far as deltas, then
/// exactly one completed reply carrying the final usage.
public enum ModelStreamEvent: Equatable, Sendable {
    case delta(String)
    case completed(ModelReply)
}
