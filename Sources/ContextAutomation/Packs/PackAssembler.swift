import ContextDocuments
import ContextDomain
import ContextIndex
import ContextVault
import Foundation

/// Why a pack could not be opened at all.
public enum PackError: Error, Equatable, Sendable {
    /// Missing, private, outside the vault: all the same from outside.
    case notFound
    case notAPack
    /// Marked Client data, and this AI is not on its list.
    case notListed(ai: String?)

    public var message: String {
        switch self {
        case .notFound: return "No pack was found there. Check the path and try again."
        case .notAPack: return "That note is not a pack: it has no `type: pack` line."
        case .notListed:
            return "This pack is marked Client data. Only the AIs listed on it may open it, and this one is not listed. "
                + "The person can add it on the pack."
        }
    }
}

/// What came of one item of a pack.
public struct PackItemResult: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case included
        /// Missing, private, hidden, or changed while it was read. These all
        /// look the same, and nothing says which.
        case unavailable
        /// It would take the pack over its token limit.
        case overBudget
        /// This version of Context cannot make it, or it failed. The reason
        /// holds no path and none of the file's words.
        case left(reason: String)
    }

    /// Counted from 0, in the order of the pack.
    public let index: Int
    public let item: PackItem
    /// What the screen shows. A name for what is there, "Item 3" for what is
    /// not: a private note's name is never said.
    public let label: String
    /// "pages 3 and 4", "words only", "Everything tagged #vpn".
    public let detail: String
    /// What it costs, with the line that names it. It counts toward `total`
    /// only when `state` is `.included`. For one past the limit it is what it
    /// would have cost, estimated from the first pages for a PDF too long to fit.
    public let tokens: Int
    public let state: State
    /// What it is made of, ready to send. Empty unless `.included`.
    public let pieces: [Handover]
    /// How many parts the person blacked out of it by hand.
    public let markedOut: Int
    /// For a tag: how many notes came in. One for the others.
    public let notes: Int
    /// What dropping the pictures of a file's pages would save.
    public let wordsOnlySaving: Int?

    public var isIncluded: Bool { state == .included }
    /// Only the start of it comes: the whole is past what one item may bring.
    public var isCut: Bool { PackAssembler.isCut(pieces) }

    var pictures: Int { pieces.count { if case .picture = $0 { true } else { false } } }
}

/// A pack as an AI gets it, and as the pack's screen draws it.
public struct PackResult: Sendable, Equatable {
    public let name: String
    public let clientData: Bool
    public let allowedAIs: [String]
    public let items: [PackItemResult]
    public let budget: Int
    /// What the items call a password, to hide it in a question about them.
    /// Never sent, shown or written down.
    public var unsent: UnsentWords = []
    /// The sum of what each included item costs, which is the number shown.
    public var total: Int { items.filter(\.isIncluded).reduce(0) { $0 + $1.tokens } }
}

/// Makes a pack: reads each item through the same gate as `read_file`, so
/// that what is private, hidden, left out by hand or blacked out is judged in
/// one place, and counts what each item costs.
public struct PackAssembler: Sendable {
    /// Notes with a tag, as vault-relative paths, most recent first. It may
    /// name private notes: each one is looked at again.
    public typealias TagLookup = @Sendable (_ tag: String, _ limit: Int, _ context: ToolContext) async throws -> [String]

    let maker: HandoverMaker
    let tags: TagLookup

    public static let defaultBudget = 50_000
    public static let budgetRange = 1_000...200_000
    /// A tag brings in at most this many notes.
    public static let mostTagged = 50
    public static let defaultTagged = 20
    /// How much of a note a tag brings in.
    public static let shortCharacters = 500
    static let largestPack = 1_048_576
    /// The most tokens one item may bring. A longer one brings its first
    /// pages, says which are missing, and costs what those pages cost.
    static let largestItem = 25_000

    public init(maker: HandoverMaker = HandoverMaker(), tags: TagLookup? = nil) {
        self.maker = maker
        self.tags = tags ?? Self.indexed
    }

    /// From the search index, which can be rebuilt. Without one nothing
    /// comes in, and the item says why.
    static let indexed: TagLookup = { tag, limit, context in
        guard FileManager.default.fileExists(atPath: context.indexURL.path) else { throw TagError.indexNotReady }
        let vault = context.workspace.vault
        let reader = IndexReader(databaseURL: context.indexURL, vaultRoot: vault.root, registry: context.registry, hiddenList: vault.hiddenList)
        defer { Task { await reader.close() } }
        do {
            let items = try await reader.items(property: "tag", equals: tag, includePrivate: false, limit: limit)
            return items.filter { !$0.isHiddenFromAI }.map(\.path)
        } catch is CancellationError { throw CancellationError() } catch { throw TagError.indexNotReady }
    }

    enum TagError: Error { case indexNotReady }

    // MARK: - Assembling

    /// - Parameters:
    ///   - packPath: the pack note, vault-relative.
    ///   - budget: the most tokens in all. Nil takes `defaultBudget`.
    public func assemble(packPath: String, context: ToolContext, budget: Int? = nil) async throws -> PackResult {
        try await make(packPath: packPath, context: context, budget: budget, asksList: true)
    }

    /// For the pack's own screen, where the person is looking: the list of a
    /// Client data pack is not asked, because it may still be empty. All else is
    /// read, judged and counted as in `assemble`, so the screen shows just what
    /// `context`'s AI would get. Never answer an AI with it.
    public func look(packPath: String, context: ToolContext, budget: Int? = nil) async throws -> PackResult {
        try await make(packPath: packPath, context: context, budget: budget, asksList: false)
    }

    private func make(packPath: String, context: ToolContext, budget: Int?, asksList: Bool) async throws -> PackResult {
        let budget = min(max(budget ?? Self.defaultBudget, Self.budgetRange.lowerBound), Self.budgetRange.upperBound)
        var gate = FileGate(vault: context.workspace.vault, largestFile: Self.largestPack, agent: context.agent)
        // The list is checked below, so as to say why.
        gate.opensClientPacks = true
        if let file = gate.locate(packPath)?.url { gate.companionNames = await context.companionNames(beside: file) }
        let allowed: FileGate.Allowed
        do { allowed = try gate.open(packPath) } catch { throw PackError.notFound }
        guard let data = try? allowed.file.data(limit: Self.largestPack), let text = NoteFileText.decode(data) else { throw PackError.notFound }
        try gate.confirm(allowed)
        guard let manifest = PackManifest(parsing: text) else { throw PackError.notAPack }
        // Before any item is touched.
        if asksList, manifest.clientData, !manifest.lists(context.agent) { throw PackError.notListed(ai: context.agent) }

        var results: [PackItemResult] = []
        var spent = 0
        // Each item is covered by itself, and they go together.
        let names = BlackOutNames()
        for (index, item) in manifest.items.enumerated() {
            try Task.checkCancellation()
            var result = await BlackOutNames.$current.withValue(names) { [spent] in
                await make(item, index: index, remaining: budget - spent, context: context)
            }
            if result.isIncluded {
                if spent + result.tokens > budget {
                    result = result.with(state: .overBudget)
                } else { spent += result.tokens }
            }
            results.append(result)
        }
        // A pack that became private while it was being made is gone.
        do { try gate.confirm(try gate.open(packPath)) } catch { throw PackError.notFound }
        let name = URL(fileURLWithPath: allowed.path).deletingPathExtension().lastPathComponent
        return PackResult(
            name: flattened(name), clientData: manifest.clientData, allowedAIs: manifest.allowedAIs, items: results.map { $0.hiding(names.values) },
            budget: budget, unsent: UnsentWords(names.values))
    }

    // MARK: - One item

    private func make(_ item: PackItem, index: Int, remaining: Int, context: ToolContext) async -> PackItemResult {
        let nothing = "Item \(index + 1)"
        func result(_ state: PackItemResult.State, label: String? = nil, tokens: Int = 0, pieces: [Handover] = [],
                    marked: Int = 0, notes: Int = 0, saving: Int? = nil) -> PackItemResult {
            PackItemResult(index: index, item: item, label: label ?? nothing, detail: item.detail, tokens: tokens, state: state,
                           pieces: pieces, markedOut: marked, notes: notes, wordsOnlySaving: saving)
        }
        // Made as large as an item may be, whatever is left, so that what the
        // pack has room for never decides how much of an item comes. The sum
        // afterwards turns it away, and the screen shows its price.
        var request = HandoverRequest(size: context.app.size, takesPictures: context.app.takesPictures)
        request.maxTokens = Self.largestItem

        switch item {
        case .unknown:
            return result(.left(reason: "This version of Context can't read this line of the pack."))
        case .note(let path):
            return await drawn(path, request, item, index, remaining: remaining, context)
        case .file(let path, let pages, let wordsOnly):
            if let pages { request.part = .pages(pages) }
            if wordsOnly { request.forms = [.words] }
            var made = await drawn(path, request, item, index, remaining: remaining, context)
            guard made.isIncluded, made.tokens <= remaining, !wordsOnly, made.pictures > 0 else { return made }
            // Offer to leave the pictures out when they are what costs.
            var words = request
            words.forms = [.words]
            let cheaper = await single(path, words, .file(path: path, pages: pages, wordsOnly: true), index, context)
            if cheaper.isIncluded, cheaper.tokens < made.tokens {
                made = made.with(saving: made.tokens - cheaper.tokens)
            }
            return made
        case .board(let path, let region):
            if let region {
                request.part = .region(PassageArea(page: 1, x: region.x, y: region.y, width: region.width, height: region.height))
            }
            let made = await drawn(path, request, item, index, remaining: remaining, context)
            // The part of a board is cut by the board editor, which the
            // engine doesn't have. The whole board would show what the person
            // meant to leave out, so none of it goes.
            if region != nil, case .left = made.state {
                return made.with(state: .left(reason: "A part of a board can't be cut here yet, so the board was left out."))
            }
            return made
        case .table(let path, let query):
            request.forms = [.data]
            var made = await single(path, request, item, index, context)
            if made.isIncluded, let query {
                // Words from the pack's author are reference too.
                let line = Handover.text("Question to ask of it: \(flattened(query))")
                made = made.with(adding: line)
            }
            return made
        case .tag(let tag, let limit):
            return await tagged(tag, limit: limit, remaining: remaining, request, item, index, context)
        }
    }

    /// A file that may have pages to draw, which is what takes time. Drawing
    /// stops soon after the pack is full, and the price of the rest is
    /// estimated. What does fit is just as it would be with room to spare.
    private func drawn(_ path: String, _ request: HandoverRequest, _ item: PackItem, _ index: Int, remaining: Int,
                       _ context: ToolContext) async -> PackItemResult {
        guard request.takesPictures, request.forms == nil else { return await single(path, request, item, index, context) }
        // Room for two pictures more than fit, so that none is made smaller.
        var short = request
        short.maxTokens = min(request.maxTokens, max(remaining, 500) + 2 * request.size.maxTokens)
        let made = await single(path, short, item, index, context)
        guard short.maxTokens < request.maxTokens, made.isIncluded, Self.isCut(made.pieces) else { return made }
        // Not cut by the limit, or only words, which take no time: in full.
        guard made.tokens > remaining, made.pictures > 0 else { return await single(path, request, item, index, context) }
        var pages = made.pictures
        if case .pages(let list) = request.part { pages = list.count } else {
            var facts = request
            facts.forms = [.data]
            struct Facts: Decodable { let pages: Int }
            for case .data(let data) in await single(path, facts, item, index, context).pieces {
                pages = (try? JSONDecoder().decode(Facts.self, from: data))?.pages ?? pages
            }
        }
        let price = made.tokens * max(made.pictures, min(pages, maker.limits.pictures)) / made.pictures
        return made.with(state: .overBudget, tokens: max(made.tokens, min(price, request.maxTokens)))
    }

    /// Whether the handover says that some of the file is missing. A file with
    /// these words in it is only made once more.
    static func isCut(_ pieces: [Handover]) -> Bool {
        pieces.contains { if case .text(let text) = $0 { text.hasPrefix("Not sent: ") || text.contains("[Cut here: ") } else { false } }
    }

    /// One file as the pack's item.
    private func single(_ path: String, _ request: HandoverRequest, _ item: PackItem, _ index: Int, _ context: ToolContext) async -> PackItemResult {
        let fetched = await fetch(path, request, context)
        switch fetched {
        case .cancelled, .unavailable:
            return PackItemResult(index: index, item: item, label: "Item \(index + 1)", detail: item.detail, tokens: 0,
                                  state: .unavailable, pieces: [], markedOut: 0, notes: 0, wordsOnlySaving: nil)
        case .failed(let reason):
            return PackItemResult(index: index, item: item, label: "Item \(index + 1)", detail: item.detail, tokens: 0,
                                  state: .left(reason: reason), pieces: [], markedOut: 0, notes: 0, wordsOnlySaving: nil)
        case .made(let pieces, let marked, let name):
            let label = flattened(name)
            let heading = Self.heading(index, label, item.detail)
            let all = [Handover.text(heading)] + pieces
            return PackItemResult(index: index, item: item, label: label, detail: item.detail, tokens: Self.tokens(all),
                                  state: .included, pieces: all, markedOut: marked, notes: 1, wordsOnlySaving: nil)
        }
    }

    private func tagged(_ rawTag: String, limit: Int?, remaining: Int, _ request: HandoverRequest, _ item: PackItem, _ index: Int,
                        _ context: ToolContext) async -> PackItemResult {
        func left(_ reason: String) -> PackItemResult {
            PackItemResult(index: index, item: item, label: "Item \(index + 1)", detail: item.detail, tokens: 0,
                           state: .left(reason: reason), pieces: [], markedOut: 0, notes: 0, wordsOnlySaving: nil)
        }
        let tag = rawTag.hasPrefix("#") ? String(rawTag.dropFirst()) : rawTag
        guard !tag.isEmpty, tag.first?.isLetter == true, tag.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || "0123456789_/-".unicodeScalars.contains($0)) }) else {
            return left("This is not a tag name.")
        }
        let most = min(max(limit ?? Self.defaultTagged, 1), Self.mostTagged)
        let paths: [String]
        do { paths = try await tags(tag, Self.mostTagged * 4, context) } catch is CancellationError {
            return left("Stopped.")
        } catch { return left("The list of tags is not ready yet, so nothing was brought in.") }

        var pieces: [Handover] = [], marked = 0, count = 0
        var seen = Set<String>()
        for path in paths where count < most && seen.insert(path).inserted {
            // Past what the pack can hold, the rest would only be thrown away.
            if count > 0, Self.tokens(pieces) > max(remaining, 500) { break }
            if case .made(let made, let m, let name) = await fetch(path, request, context) {
                let label = flattened(name)
                pieces.append(.text("Short version of \(label)"))
                pieces += made.map(Self.short)
                marked += m
                count += 1
            }
        }
        guard count > 0 else { return left("No note carries this tag, or none of them may be shared.") }
        let heading = Self.heading(index, "Everything tagged #\(tag)", "\(count) note\(count == 1 ? "" : "s"), short versions")
        let all = [Handover.text(heading)] + pieces
        return PackItemResult(index: index, item: item, label: "#\(tag)", detail: item.detail, tokens: Self.tokens(all),
                              state: .included, pieces: all, markedOut: marked, notes: count, wordsOnlySaving: nil)
    }

    // MARK: - Reading a file

    private enum Fetched {
        case made([Handover], marked: Int, name: String)
        case unavailable
        case failed(String)
        case cancelled
    }

    private func fetch(_ path: String, _ request: HandoverRequest, _ context: ToolContext) async -> Fetched {
        var gate = FileGate(vault: context.workspace.vault, largestFile: maker.limits.fileBytes, agent: context.agent)
        if let file = gate.locate(path)?.url { gate.companionNames = await context.companionNames(beside: file) }
        do {
            // A pack brought in as an item is judged as `read_pack` would: an
            // AI not on a Client data pack's list finds it not there.
            let allowed = try gate.open(path)
            let pieces = try await maker.make(request, file: allowed.file, name: flattened(allowed.path), marks: allowed.marks)
            try gate.confirm(allowed)
            return .made(pieces, marked: allowed.marks.ids.count, name: allowed.path)
        } catch is CancellationError {
            return .cancelled
        } catch FileGate.Refusal.notFound {
            return .unavailable
        } catch FileGate.Refusal.failed(let error) {
            return .failed(error.message)
        } catch let error as HandoverError {
            // It may have become private while it was being read.
            do { _ = try gate.open(path) } catch FileGate.Refusal.notFound { return .unavailable } catch {}
            return .failed(error.message)
        } catch {
            return .failed("Context couldn't read this item.")
        }
    }

    // MARK: - Counting

    static func heading(_ index: Int, _ label: String, _ detail: String) -> String {
        "Item \(index + 1): \(label)" + (detail.isEmpty ? "" : " (\(detail))")
    }

    /// What one piece costs: words by the handover's own measure, a picture by
    /// its size, and the line that names it.
    static func tokens(_ pieces: [Handover]) -> Int {
        pieces.reduce(0) { sum, piece in
            switch piece {
            case .text(let text): return sum + PackManifest.tokens(ofText: text)
            case .picture(let picture): return sum + picture.tokens + PackManifest.tokens(ofText: picture.label)
            case .data(let data): return sum + (data.count + 2) / 3
            }
        }
    }

    /// The start of a note's words, cut at a line when it can be. The words are
    /// already blacked out, so cutting them hides nothing and shows no half key.
    static func short(_ piece: Handover) -> Handover {
        guard case .text(let text) = piece, text.count > shortCharacters else { return piece }
        let head = String(text.prefix(shortCharacters))
        let cut = head.lastIndex(of: "\n").map { String(head[..<$0]) }.flatMap { $0.count >= shortCharacters / 2 ? $0 : nil } ?? head
        return .text(cut + "\n… (short version)")
    }
}

extension PackItemResult {
    fileprivate init(copying other: PackItemResult, state: State? = nil, pieces: [Handover]? = nil, tokens: Int? = nil, saving: Int?? = nil) {
        self.init(index: other.index, item: other.item, label: other.label, detail: other.detail, tokens: tokens ?? other.tokens,
                  state: state ?? other.state, pieces: pieces ?? other.pieces, markedOut: other.markedOut, notes: other.notes,
                  wordsOnlySaving: saving ?? other.wordsOnlySaving)
    }

    /// Now over the limit: its words are not kept.
    fileprivate func with(state: State, tokens: Int? = nil) -> PackItemResult { PackItemResult(copying: self, state: state, pieces: [], tokens: tokens) }
    fileprivate func with(saving: Int) -> PackItemResult { PackItemResult(copying: self, saving: .some(saving)) }
    /// Without what another item calls a password.
    fileprivate func hiding(_ values: [String]) -> PackItemResult {
        guard !values.isEmpty, !pieces.isEmpty else { return self }
        func hide(_ text: String) -> String {
            let covered = BlackOut.hide(values, in: text)
            BlackOutTally.current?.add(covered.secrets)
            return covered.text
        }
        let hidden = pieces.map { piece -> Handover in
            switch piece {
            case .text(let text): return .text(hide(text))
            case .picture(var picture):
                picture.label = hide(picture.label)
                return .picture(picture)
            case .data: return piece
            }
        }
        return hidden == pieces ? self : PackItemResult(copying: self, pieces: hidden, tokens: PackAssembler.tokens(hidden))
    }

    fileprivate func with(adding piece: Handover) -> PackItemResult {
        PackItemResult(copying: self, pieces: pieces + [piece], tokens: tokens + PackAssembler.tokens([piece]))
    }
}
