import ContextAI
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Foundation

/// "How I write": once a week, shows a model what the person wrote and holds
/// what it would change in their note with `type: voice`, for them to keep or
/// undo. Nothing in the note changes before that.
///
/// It learns from the pages the writer learns from and by the same rules, and
/// is stricter in one: the note is for every page, so a page about any client
/// stays out. Everything is looked at again right before it is sent.
struct VoiceJob: RefreshJob {
    let id = "voice"
    let title = "How I write"
    let about = "Reads what you wrote and suggests changes to your note"
    let detail: String? = "from what you wrote that week"
    let usesModel = true
    let changesNote = true
    let times: [RefreshWhen] = [.weekly(weekday: 1, hour: 21), .weekly(weekday: 6, hour: 17), .weekly(weekday: 2, hour: 8), .daily(hour: 21, weekdaysOnly: false)]

    static let turnPrefix = "voice-"
    /// It reads what is newer than a week before it last looked. A missed week
    /// is made up for, but not a whole season.
    static let days = 7.0, mostDays = 28.0
    /// The most pages that are read to find the few that go.
    static let mostRead = 60
    /// What a new note starts with.
    static let newNote = "---\ntype: voice\n---\n# How I write\n"

    /// The place of the note, made when there is none yet. The index hears of a
    /// new one only after a while, so Scratch itself is asked first.
    @MainActor static func makeNote(in workspace: Workspace) -> String? {
        let store = workspace.store(for: .scratch)
        if let known = store.liveNotes.first(where: { MarkdownDocument(parsing: $0.text).value(for: "type")?.lowercased() == "voice" }) {
            return store.fileURL(id: known.id).flatMap(workspace.turnPath)
        }
        guard case .note(let id)? = try? workspace.apply(.createNote(.scratch, text: newNote)) else { return nil }
        for n in 1...9 where (try? workspace.apply(.renameNote(.scratch, id: id, name: n == 1 ? "How I write" : "How I write \(n)"))) != nil { break }
        return store.fileURL(id: id).flatMap(workspace.turnPath)
    }

    /// What the app gives it. `save` puts what is being typed on the disk.
    struct Desk: Sendable {
        /// Nil for `reader` until the whole vault has been looked through.
        var places: @MainActor @Sendable () -> (vault: BaseVault, reader: IndexReader?)?
        var writing: @MainActor @Sendable () -> WritingSettings
        var client: @MainActor @Sendable () -> ModelClient
        var ledger: WriterLedger
        var save: @MainActor @Sendable () -> Void
        var hold: @MainActor @Sendable (AgentEditRequest) throws -> Void
    }

    var desk: Desk

    private struct Kept: Sendable {
        var vault: BaseVault
        var path: String
        /// The note's file as it was read.
        var data: Data
        var file: String
        var request: VoiceRequest
        /// The hash of every page that goes.
        var pages: [String: String]
    }

    // MARK: - Its note

    func note() async -> RefreshNote? {
        // Unknown is not the same as none.
        guard let (vault, reader) = await desk.places(), let reader, let items = try? await reader.aiItems(includePrivate: true, limit: 5, aiKinds: [.voice]) else { return nil }
        guard let path = items.first?.path else { return RefreshNote(path: nil) }
        return RefreshNote(path: path, held: await Self.held(path, vault))
    }

    private static func held(_ path: String, _ vault: BaseVault) async -> Int {
        await Task.detached(priority: .utility) {
            Workspace(vault: vault).agentTurns().turns.filter { $0.id.hasPrefix(turnPrefix) }.flatMap(\.waiting).count { $0.path == path }
        }.value
    }

    // MARK: - Reading

    func read(_ question: RefreshQuestion) async throws -> RefreshReading {
        await desk.save()
        let later = RefreshStop.waits(until: question.now.addingTimeInterval(RefreshPlanner.backOff[0]), .notReady)
        guard let (vault, reader) = await desk.places(), let reader else { throw later }
        let writing = await desk.writing()
        guard let gate = WriterSources.Gate(vault) else { throw RefreshStop.needsPerson(.unsure) }
        let (names, isWhole) = await WriterSources.names(of: reader, vault)
        guard let names else { throw later }
        // Whose a page is, and which words are an AI's, must be known for certain.
        guard isWhole, let aiMarks = await desk.ledger.marks(vault) else { throw RefreshStop.needsPerson(.unsure) }

        // The note.
        guard let items = try? await reader.aiItems(includePrivate: true, limit: 5, aiKinds: [.voice]) else { throw later }
        guard !items.isEmpty else { throw RefreshStop.needsPerson(.noNote) }
        guard let (path, data, file) = items.lazy.compactMap({ item -> (String, Data, String)? in
            guard let data = gate.data(item.path), gate.refusal(vault.url(forRelativePath: item.path), data) == nil, let text = WriterSources.text(data) else { return nil }
            return (item.path, data, text)
        }).first else { throw RefreshStop.needsPerson(.hiddenNote) }
        guard BlackOut.cover(file).spots.isEmpty else { throw RefreshStop.needsPerson(.holdsSecret) }
        guard !PartsPlanner.namesClient(path + "\n" + file, clients: names) else { throw RefreshStop.needsPerson(.namesClient) }
        guard await Self.held(path, vault) == 0 else { throw RefreshStop.needsPerson(.stillWaiting) }
        let editedAt = (try? vault.url(forRelativePath: path).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate

        // The pages, the newest first.
        // What was read already is known by its hash and left out.
        let since = max(min(question.now, question.lastLooked ?? question.now).addingTimeInterval(-Self.days * 86_400), question.now.addingTimeInterval(-Self.mostDays * 86_400))
        let learn = writing.learnFrom.map(PartsPlanner.tag).filter { !$0.isEmpty }
        guard !learn.isEmpty else { return RefreshReading([], editedAt: editedAt) }
        let tests: [NoteRowFilter] = learn.flatMap { [.test(key: "", op: .hasTag, value: $0), .test(key: "type", op: .equals, value: $0)] }
        let query = NoteRowQuery(
            filter: .any(tests), columns: [], sort: [NoteRowSort(key: "file.mtime", descending: true)], limit: NoteRowQuery.mostPerPage, scanLimit: NoteRowQuery.mostScanned)
        guard let rows = try? await reader.rows(query, includePrivate: true).rows else { throw later }
        var sources: [PartsSource] = [], hashes: [String: String] = [:]
        for row in rows.filter({ $0.modified >= since && $0.path != path }).prefix(Self.mostRead) {
            guard let (source, mark) = gate.source(row.path, .page), let mark, !question.seen.has(RefreshInput(id: row.path, hash: mark.hash)) else { continue }
            sources.append(source)
            hashes[row.path] = mark.hash
        }
        var rules = PartsRules()
        (rules.learnFrom, rules.neverFrom) = (writing.learnFrom, writing.neverFrom)
        // For a page without a text, which is about nobody.
        let reading = PartsReading(page: PartsPage(id: path, title: "", text: ""), sources: sources, clients: names, aiMarks: aiMarks)
        var request = VoiceRequest(note: MarkdownDocument(parsing: file).body, samples: []), pages: [String: String] = [:]
        for source in PartsPlanner.learnable(reading, rules: rules) where request.samples.count < VoiceRequest.mostSamples {
            guard let hash = hashes[source.id], let sample = VoiceRequest.sample(from: source.text, aiMarks: aiMarks) else { continue }
            var more = request
            more.samples.append(sample)
            // One always goes in: when even that is too much, the runner says so.
            guard request.samples.isEmpty || more.tokens <= question.maxTokens else { break }
            request = more
            pages[source.id] = hash
        }
        return RefreshReading(
            pages.map { RefreshInput(id: $0.key, hash: $0.value) }, tokens: request.tokens, editedAt: editedAt,
            kept: Kept(vault: vault, path: path, data: data, file: file, request: request, pages: pages))
    }

    // MARK: - The work

    /// Takes the tokens at the meter and gives them back: the call itself asks
    /// again. Nothing has been sent when this says no.
    func ask(_ tokens: Int) async throws {
        let client = await desk.client()
        guard client.apiKey?.isEmpty == false else { throw RefreshStop.needsPerson(.noKey) }
        do { try await client.gate?(.style, client.config.model, tokens, UUID())?() } catch { throw Self.stop(error) }
    }

    func run(_ reading: RefreshReading, _ spent: RefreshSpent) async throws -> RefreshDone {
        guard let kept = reading.kept as? Kept else { return RefreshDone(changes: 0) }
        var client = await desk.client()
        client.fallbackModel = nil
        client.transport = CoveringTransport(base: client.transport)
        client.usageSink = { [sink = client.usageSink] record in
            sink?(record)
            spent.add(record.use.input + record.use.output)
        }
        // Last before it leaves, after the meter: is it all still the same,
        // and may it still go?
        client.gate = { [gate = client.gate] job, model, tokens, call in
            let release = try await gate?(job, model, tokens, call)
            guard Self.isSame(kept), Self.mayStillGo(kept, unchanged: true) else {
                release?()
                throw RefreshStop.failed(.failed)
            }
            return release
        }
        let reply: ModelReply
        do {
            reply = try await client.complete(job: .style, system: VoiceRequest.system, user: kept.request.user, maxOutputTokens: VoiceRequest.outputCap)
        } catch { throw Self.stop(error) }
        guard !BlackOut.holdsMark(reply.text), let changes = try? kept.request.changes(from: reply.text, in: kept.file) else { throw RefreshStop.failed(.badAnswer) }
        guard !changes.isEmpty else { return RefreshDone(changes: 0) }

        await desk.save()
        // A page made private meanwhile leaves no trace of itself in the note.
        // One that was only written on does: the answer is paid for, and the
        // page is new again next time by its new hash.
        guard Self.mayStillGo(kept, unchanged: false) else { throw RefreshStop.failed(.failed) }
        // Last, so that a note that is private now is not taken for an edited one.
        guard Self.isSame(kept) else { throw RefreshStop.edited }
        try await desk.hold(AgentEditRequest(
            path: kept.path, base: NoteVersion.of(kept.data), changes: changes.map { AgentReplacement(find: $0.find, replace: $0.replace, why: "From what you wrote lately") },
            turn: Self.turnPrefix + UUID().uuidString, agent: AgentName.clean(reply.model) ?? "AI", asked: title, did: "Looked at \(kept.pages.count == 1 ? "a page" : "\(kept.pages.count) pages") you wrote lately"))
        return RefreshDone(changes: changes.count)
    }

    /// The note's file is the one that was read.
    private static func isSame(_ kept: Kept) -> Bool { WriterSources.Gate(kept.vault)?.data(kept.path) == kept.data }

    /// No page, nor the note, is kept from AIs or about a client by now.
    /// `unchanged` asks for the very same pages too.
    private static func mayStillGo(_ kept: Kept, unchanged: Bool) -> Bool {
        guard let gate = WriterSources.Gate(kept.vault), let note = gate.data(kept.path),
              gate.refusal(kept.vault.url(forRelativePath: kept.path), note) == nil else { return false }
        return kept.pages.allSatisfy { path, hash in
            // By the same hash it is the same page, but its project can be for
            // a client now, and that is said in another file.
            guard let (source, mark) = gate.source(path, .page) else { return false }
            return source.blocked == nil && source.clients.isEmpty && (!unchanged || mark?.hash == hash)
        }
    }

    static func stop(_ error: any Error, now: Date = Date()) -> any Error {
        guard let error = error as? ModelError else { return error }
        return switch error {
        case .waitsUntil(let date), .backgroundWaitsUntilTomorrow(let date): RefreshStop.waits(until: date, .dailyLimit)
        case .usageStoreUnavailable: RefreshStop.waits(until: now.addingTimeInterval(RefreshPlanner.backOff[0]), .countsUnknown)
        case .tooLargeNeedsApproval: RefreshStop.needsPerson(.tooLarge)
        case .gateRefused: RefreshStop.needsPerson(.allPaused)
        case .missingKey, .unauthorized: RefreshStop.needsPerson(.noKey)
        case .badResponse: RefreshStop.failed(.badAnswer)
        case .rateLimited, .timedOut, .unreachable, .answered, .unavailable: RefreshStop.failed(.unreachable)
        }
    }
}
