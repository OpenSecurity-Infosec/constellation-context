import AppKit
import ContextAI
import ContextDomain
import ContextStore
import ContextVault

/// Fills in the rough lines of a note after a call (board 2). They stay as
/// they were typed. What is missing goes below each as one proposal, held in
/// the page like every change of an AI, and each sentence can say where it is
/// from.
///
/// It is asked for in the Note menu or in the box (⌘J, "fill in"), never by
/// itself, and the box says that it is at work. The person may type meanwhile.
@MainActor
enum FillIn {
    /// Sent alone in the box, these start it.
    static let words: Set<String> = ["fill in", "fill this in", "fill in my lines", "fill in the lines", "fill in my notes", "fill in the gaps", "fill in what is missing", "fill in what’s missing", "fill in what's missing"]
    static let asked = "Fill in my lines"
    private nonisolated static let waits = "Keep or undo what was filled in here first."

    static func start(in box: PromptBox) {
        box.run("Filling in your lines…") { env in try await run(env) }
    }

    private struct Page: Sendable {
        var pad: Pad
        var id: UUID
        var workspace: Workspace

        /// Its file and its place in the vault, which a rename changes.
        @MainActor var file: (url: URL, path: String)? {
            workspace.store(for: pad).file(id: id).flatMap { file in workspace.turnPath(of: file.url).map { (file.url, $0) } }
        }
    }

    private static func run(_ env: PromptEnvironment) async throws {
        guard env.hasPage(), let target = env.note(), target.pad != .clipboard else { throw PromptRefusal("Only notes in your Context pads can be filled in for now.") }
        env.editor.commitComposition()
        env.flush()
        guard !env.editor.held.marks.contains(where: { !$0.from.isEmpty }) else { throw PromptRefusal(waits) }
        let workspace = env.workspace(), vault = workspace.vault
        let page = Page(pad: target.pad, id: target.id, workspace: workspace)
        guard let path = page.file?.path else { throw PromptRefusal("This note can’t take changes here.") }
        do { _ = try vault.hiddenFromAIs() } catch { throw PromptRefusal(HiddenListError.messageForPerson) }
        let index = NoteTableSource.of(env.editor.notes)?.index
        let places = WriterPlaces(vault: vault, path: path, reader: index?.vaultRoot == vault.root ? index?.reader : nil)
        let filler = NoteFiller(client: env.jobClient(.fillIn), textGuard: ContextWindowController.textGuard(vault), maxTokens: ContextSettings.shared.models.resolved(ModelJob.fillIn.rawValue)?.maxTokens)
        let rules = WriterSettingsMap.rules(from: ContextSettings.shared.writing)

        // Nothing of this is on the main thread: a note can be long, and a
        // project can have many.
        let (sent, reply) = try await answer(page, places, filler, rules)
        for _ in 0..<3 {
            try Task.checkCancellation()
            if let now = env.note(), now.pad == target.pad, now.id == target.id { env.flush() }
            guard let file = page.file else { throw PromptRefusal("The note is gone, so nothing was added.") }
            let (changes, version, old) = try await changes(reply.additions, sent: sent, in: file, workspace)
            try Task.checkCancellation()
            let lines = changes.count == 1 ? "1 line" : "\(changes.count) lines"
            let request = AgentEditRequest(
                path: file.path, base: version, changes: changes, turn: "fill-" + UUID().uuidString, agent: AgentName.clean(reply.model) ?? "AI",
                asked: asked, did: "Added what was missing below \(lines)" + (reply.hasGap ? ". What stands near a password wasn’t sent" : ""))
            do {
                _ = try workspace.apply(.agent(.edit(request, saving: .hold)))
            } catch AgentEditError.stale {
                // Saved once more since it was read, by this window or another program.
                continue
            } catch let error as AgentEditError {
                throw PromptRefusal(PromptBox.sentence(error))
            } catch {
                throw PromptRefusal("The additions could not be held. Nothing was changed.")
            }
            // These take the place of what no longer fitted its line.
            for (turn, ids) in old { _ = try? workspace.apply(.turn(.drop(turn: turn, changes: ids))) }
            return env.editor.notes.held.refresh()
        }
        throw PromptRefusal("The note kept changing, so nothing was added. Ask again.")
    }

    private nonisolated static func answer(_ page: Page, _ places: WriterPlaces, _ filler: NoteFiller, _ rules: PartsRules) async throws -> (sent: String, reply: FillInReply) {
        if let why = await ContextWindowController.whyKept(page.pad, page.id, in: page.workspace) { throw why }
        guard let file = await page.file, let data = try? Data(contentsOf: file.url), let text = plain(data)?.text else { throw PromptRefusal("This note can’t be read.") }
        guard PackManifest.mayOpen(text, ai: nil) else { throw AIActionError.clientData }
        // Before anything is paid for.
        _ = try outdated(in: file.path, data, page.workspace)
        let sources = await FillInSources.find(places, text: text, rules: rules), isBack = Flag()
        let reply: FillInReply
        do {
            reply = try await filler.fill(
                text, added: added(in: page.workspace), passages: sources.passages, known: LensGuard.names(ofPage: text)
            ) {
                if let why = await ContextWindowController.whyKept(page.pad, page.id, in: page.workspace) { return why }
                guard let file = await page.file, let now = (try? Data(contentsOf: file.url)).flatMap(plain)?.text else { return PromptRefusal("The note is gone or can’t be read, so nothing was added.") }
                var places = places
                places.path = file.path
                // The first time nothing has gone yet, the second time it has.
                let isFirst = isBack.raise()
                return FillInSources.mayStillGo(sources, page: now, places, sameWords: isFirst) ? nil
                    : PromptRefusal(isFirst ? "A note it would read from has changed just now, so nothing was sent. Ask again." : "A note it read from can’t be shown to an AI any more, so its answer was dropped.")
            }
        } catch let error as FillInError { throw PromptRefusal(error.message) }
        return (text, reply)
    }

    /// The lines that were filled in before and kept. They are no rough lines,
    /// and nothing goes below them. From every note, for this one may have had
    /// another name then.
    private nonisolated static func added(in workspace: Workspace) -> Set<String> {
        Set(workspace.agentTurns().turns.flatMap(\.changes).filter { $0.state == .kept && $0.from?.isEmpty == false }.flatMap { change in
            LineEndings.plain(String(change.replace.dropFirst(change.find.count))).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        })
    }

    /// What waits here from before and no longer fits its line, by turn. The
    /// page shows none of it, so it stands in nobody's way. Refuses when
    /// something waits that can be kept: from the other window, say, where the
    /// same was asked for and which was first.
    private nonisolated static func outdated(in path: String, _ data: Data, _ workspace: Workspace) throws -> [String: Set<Int>] {
        let turns = workspace.agentTurns().turns.filter { $0.waiting.contains { $0.path == path && $0.from?.isEmpty == false } }
        guard !turns.isEmpty else { return [:] }
        let marks = Workspace.agentMarks(for: path, in: String(decoding: data, as: UTF8.self), turns: turns).filter { !$0.from.isEmpty }
        guard marks.allSatisfy(\.isConflicted) else { throw PromptRefusal(waits) }
        return Dictionary(grouping: marks, by: \.turn).mapValues { Set($0.map(\.change)) }
    }

    /// Without those that would have a password show: one is known by the line
    /// above it, so nothing can come in between.
    private nonisolated static func hidingAll(_ changes: [AgentReplacement], in text: String, from start: Int) -> [AgentReplacement] {
        let bytes = Array(text.utf8)
        func words(_ bytes: [UInt8]) -> [[UInt8]] { BlackOut.cover(String(decoding: bytes, as: UTF8.self)).spots.map { Array(bytes[$0.source]) } }
        let secrets = words(bytes)
        guard !secrets.isEmpty else { return changes }
        func hides(_ some: [AgentReplacement]) -> Bool {
            var after = bytes
            for change in some.sorted(by: { ($0.at ?? 0) > ($1.at ?? 0) }) {
                guard let at = change.at.map({ $0 - start }) else { return false }
                after.replaceSubrange(at..<(at + change.find.utf8.count), with: change.replace.utf8)
            }
            var left = Dictionary(grouping: words(after)) { $0 }.mapValues(\.count)
            return secrets.allSatisfy { secret in
                left[secret, default: 0] -= 1
                return left[secret, default: 0] >= 0
            }
        }
        return hides(changes) ? changes : changes.filter { hides([$0]) }
    }

    /// The additions as changes to the file as it is now, and what they take
    /// the place of.
    private nonisolated static func changes(
        _ additions: [FillInAddition], sent: String, in file: (url: URL, path: String), _ workspace: Workspace
    ) async throws -> ([AgentReplacement], version: String, old: [String: Set<Int>]) {
        guard let data = try? Data(contentsOf: file.url), let (text, start) = plain(data) else { throw PromptRefusal("The note is gone or can’t be read, so nothing was added.") }
        let old = try outdated(in: file.path, data, workspace)
        let places = FillInPage.place(additions.map(\.line), from: sent, to: text)
        let changes = additions.compactMap { addition -> AgentReplacement? in
            guard let line = places[addition.line] else { return nil }
            return AgentReplacement(
                find: line.text, replace: line.text + line.lineBreak + line.indent + addition.text,
                from: addition.sentences.flatMap { sentence in
                    sentence.sources.map { AgentSource(about: sentence.text, title: $0.passage.title, words: $0.quote, note: $0.passage.note) }
                }, at: start + line.range.lowerBound)
        }
        guard !changes.isEmpty else { throw PromptRefusal("You changed those lines in the meantime, so nothing was added. Ask again.") }
        let some = hidingAll(changes, in: text, from: start)
        guard !some.isEmpty else { throw PromptRefusal("What the AI added would have shown a hidden password, so nothing was added.") }
        return (some, NoteVersion.of(data), old)
    }

    /// The text of a file, and how many bytes stand in front of it.
    private nonisolated static func plain(_ data: Data) -> (text: String, start: Int)? {
        WriterSources.text(data).map { ($0, data.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0) }
    }

    /// Up once and for all, the first time it is asked.
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var isUp = false
        func raise() -> Bool {
            lock.withLock {
                defer { isUp = true }
                return !isUp
            }
        }
    }
}
