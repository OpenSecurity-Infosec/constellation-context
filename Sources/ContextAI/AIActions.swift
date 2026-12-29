import Foundation

/// What the AI can do to a note. Each produces a proposal the user
/// accepts or rejects; nothing is applied silently (Vision principle 4).
public enum AIAction: Equatable, Hashable, Sendable {
    case summarize
    case tidy
    /// Pull durable facts and decisions from the note into a project's
    /// live context.
    case extract(project: String)
    /// Shorten a project's live context without losing what is still true.
    case compact

    public var title: String {
        switch self {
        case .summarize: "Summarize"
        case .tidy: "Tidy"
        case .extract(let project): "Extract to \(project)"
        case .compact: "Compact"
        }
    }

    static let rules = """
    Reply with Markdown only: no preamble, no closing remarks, no code fence around the whole reply. \
    Keep the author's voice, facts, links, code, and checklist state. Never invent facts.
    """

    var system: String {
        switch self {
        case .summarize:
            return "You summarize a note in a few short bullet points capturing decisions, facts, and open questions. " + Self.rules
        case .tidy:
            return "You tidy a note: fix structure, headings, lists, and typos so it reads clearly. Keep every fact and the first line exactly as written. " + Self.rules
        case .extract(let project):
            return "You extract from a note only what someone working on the project \"\(project)\" must keep in mind: decisions, constraints, facts, and open questions, as short bullets. Skip anything the existing project context already says. If nothing qualifies, reply with nothing. " + Self.rules
        case .compact:
            return "You compact a project's live context: merge duplicates, drop what is clearly obsolete, and tighten wording, while keeping every fact that may still be true. Keep the first line exactly as written. " + Self.rules
        }
    }

    /// The meter job this action runs as. All four are started by a
    /// person who is waiting, so none is a background job: summarize,
    /// tidy and compact are foreground rewrites (`fillIn`), and
    /// extract reads a note (`read`).
    var job: ModelJob {
        switch self {
        case .summarize, .tidy, .compact: .fillIn
        case .extract: .read
        }
    }

    func user(note: String, projectContext: String?) -> String {
        switch self {
        case .extract:
            return "Existing project context:\n\n\(projectContext ?? "(empty)")\n\n---\n\nNote to extract from:\n\n\(note)"
        default:
            return note
        }
    }
}

/// A proposed edit: the full new text of the target and how it differs.
public struct Proposal: Equatable, Sendable {
    public var action: AIAction
    public var original: String
    public var proposed: String

    public init(action: AIAction, original: String, proposed: String) {
        self.action = action
        self.original = original
        self.proposed = proposed
    }

    public var diff: [DiffLine] { LineDiff.compute(original, proposed) }
    public var isNoChange: Bool { original == proposed }
}

/// What is looked at before text goes to a model, and in what comes back. The
/// app brings the checks, because this module knows no other.
public struct TextGuard: Sendable {
    /// A private text is never sent.
    public var isPrivate: @Sendable (String) -> Bool
    /// The text with its passwords and keys blacked out.
    public var cover: @Sendable (String) -> String
    /// The same for texts that go together: a password that one of them names is
    /// hidden in all of them.
    public var coverAll: @Sendable ([String]) -> [String]
    /// The same as `cover` without what a sentence says is one: "the password is" makes a
    /// secret of any word, and that is no answer to what the word looks like.
    public var coverShapes: @Sendable (String) -> String
    /// Whether a reply holds what stands for a blacked out password.
    public var holdsMark: @Sendable (String) -> Bool
    /// The same as `cover` for texts that go together, a page and the pieces of
    /// other notes: what is blacked out in one place is so in all of them, and
    /// where one speaks of a password every word that looks like one is. The
    /// last are secrets found by somebody else.
    public var coverTogether: @Sendable (_ page: String, _ others: [[String]], _ values: [String]) -> (page: String, others: [[String]])
    /// Which of the things said one after the other speak of a password, a PIN
    /// or the like, so that what is said around them is better not sent at all,
    /// and what may be one, to be hidden wherever it is said again.
    public var speaksOfSecret: @Sendable ([String]) -> (speak: [Bool], values: [String])

    public init(
        isPrivate: @escaping @Sendable (String) -> Bool, cover: @escaping @Sendable (String) -> String,
        holdsMark: @escaping @Sendable (String) -> Bool,
        coverAll: (@Sendable ([String]) -> [String])? = nil,
        coverShapes: (@Sendable (String) -> String)? = nil,
        coverTogether: (@Sendable (_ page: String, _ others: [[String]], _ values: [String]) -> (page: String, others: [[String]]))? = nil,
        speaksOfSecret: @escaping @Sendable ([String]) -> (speak: [Bool], values: [String]) = { ($0.map { _ in false }, []) }
    ) {
        self.speaksOfSecret = speaksOfSecret
        self.isPrivate = isPrivate
        self.cover = cover
        self.coverAll = coverAll ?? { $0.map(cover) }
        self.coverShapes = coverShapes ?? cover
        self.holdsMark = holdsMark
        self.coverTogether = coverTogether ?? { page, others, values in
            // Without a rule of its own, each by itself and the values as they are.
            func one(_ text: String) -> String { values.reduce(cover(text)) { $0.replacingOccurrences(of: $1, with: "[blacked out]") } }
            return (one(page), others.map { $0.map(one) })
        }
    }
}

/// Why there is no proposal, though the model is not to blame.
public enum AIActionError: Error, Equatable, Sendable {
    case privateNote
    case privateProject
    /// A pack only the AIs on its own list may open. Context's own model is
    /// not one of them.
    case clientData
    case blackedOutReply

    public var message: String {
        switch self {
        case .privateNote: "This note is private, so nothing was sent to the AI."
        case .privateProject: "This project's note is private, so nothing was sent to the AI."
        case .clientData: "This pack is marked Client data, so nothing was sent to Context's own model."
        case .blackedOutReply: "This note holds a password or key, which was hidden from the AI, so its answer can't replace the text. Nothing was changed. Move it to another note and try again."
        }
    }
}

public struct AIActions: Sendable {
    public var client: ModelClient
    public var textGuard: TextGuard

    public init(client: ModelClient, textGuard: TextGuard) {
        self.client = client
        self.textGuard = textGuard
    }

    /// For `.extract`, `original` and `proposed` are the project's live
    /// context before and after; otherwise they are the note itself. They hold
    /// the person's own words, passwords too: only what is sent is blacked out.
    ///
    /// `refusal` looks at the notes as they are now. It is asked last before
    /// sending, after the meter, which may wait for the person; and again when
    /// the answer is there, which is dropped if it says why.
    public func propose(
        _ action: AIAction, note: String, projectContext: String? = nil, noteID: UUID? = nil,
        refusal: @escaping @Sendable () async -> AIActionError? = { nil }
    ) async throws -> Proposal {
        guard !textGuard.isPrivate(note) else { throw AIActionError.privateNote }
        guard projectContext.map(textGuard.isPrivate) != true else { throw AIActionError.privateProject }
        var client = client
        client.gate = { [gate = client.gate] job, model, tokens, call in
            let release = try await gate?(job, model, tokens, call)
            if let reason = await refusal() {
                release?()
                throw reason
            }
            return release
        }
        // Whole, as it is sent: a label and its password may stand apart.
        let answer = try await client.complete(
            job: action.job, system: textGuard.cover(action.system),
            user: textGuard.cover(action.user(note: note, projectContext: projectContext)), noteID: noteID).text
        if let reason = await refusal() { throw reason }
        guard !textGuard.holdsMark(answer) else { throw AIActionError.blackedOutReply }
        let reply = Self.clean(answer)
        switch action {
        case .summarize:
            guard !reply.isEmpty else { return Proposal(action: action, original: note, proposed: note) }
            return Proposal(action: action, original: note, proposed: Self.join(note, "## Summary\n\n" + reply))
        case .tidy, .compact:
            return Proposal(action: action, original: note, proposed: reply.isEmpty ? note : reply + (note.hasSuffix("\n") ? "\n" : ""))
        case .extract:
            let base = projectContext ?? ""
            return Proposal(action: action, original: base, proposed: reply.isEmpty ? base : Self.join(base, reply))
        }
    }

    static func join(_ base: String, _ addition: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? addition + "\n" : trimmed + "\n\n" + addition + "\n"
    }

    /// Trims and unwraps a reply the model fenced as a whole.
    static func clean(_ reply: String) -> String {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), text.hasSuffix("```"), text.count > 6 {
            var lines = text.components(separatedBy: "\n")
            lines.removeFirst()
            if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
            text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }
}

public struct DiffLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case same, added, removed }
    public var kind: Kind
    public var text: String

    public init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }
}

/// Line diff by longest common subsequence, for showing proposals.
public enum LineDiff {
    public static func compute(_ a: String, _ b: String) -> [DiffLine] {
        let x = a.components(separatedBy: "\n")
        let y = b.components(separatedBy: "\n")
        guard x.count * y.count <= 4_000_000 else {
            return x.map { DiffLine(.removed, $0) } + y.map { DiffLine(.added, $0) }
        }
        var lcs = Array(repeating: Array(repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in stride(from: x.count - 1, through: 0, by: -1) {
            for j in stride(from: y.count - 1, through: 0, by: -1) {
                lcs[i][j] = x[i] == y[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var out: [DiffLine] = []
        var i = 0, j = 0
        while i < x.count, j < y.count {
            if x[i] == y[j] {
                out.append(DiffLine(.same, x[i])); i += 1; j += 1
            } else if lcs[i + 1][j] >= lcs[i][j + 1] {
                out.append(DiffLine(.removed, x[i])); i += 1
            } else {
                out.append(DiffLine(.added, y[j])); j += 1
            }
        }
        out += x[i...].map { DiffLine(.removed, $0) }
        out += y[j...].map { DiffLine(.added, $0) }
        return out
    }
}
