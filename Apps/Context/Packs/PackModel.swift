import AppKit
import ContextAI
import ContextAutomation
import ContextDocuments
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Foundation
import Observation

/// The open pack: what is in it, what each thing costs, who may read it and
/// who did. Every number comes from the engine that answers the AIs, and every
/// change is one edit of the note with one undo.
@MainActor
@Observable
final class PackModel {
    @ObservationIgnored unowned let library: LibraryModel
    var env: PackEnvironment { PackEnvironment.current }

    private(set) var id: LibraryItemID?
    private(set) var path: String?
    private(set) var text = ""
    private(set) var manifest = PackManifest()
    private(set) var seen: PackSeen?
    /// Why there is nothing to count.
    private(set) var trouble: String?
    private(set) var isLooking = false
    private(set) var uses: [PackReader.Use] = []
    /// The AI whose view of the pack is shown. Nil: any AI.
    private(set) var shownFor: String?
    /// One line about the last thing done.
    var notice: String?

    enum Asking: Equatable { case ready, working, answer(String, isDone: Bool), failed(String, needsSettings: Bool) }
    var isAsking = false
    var question = ""
    private(set) var asking = Asking.ready

    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var using: Task<Void, Never>?
    @ObservationIgnored private var asked: Task<Void, Never>?
    @ObservationIgnored private var boards: [Int: ReadingFromThumb] = [:]

    init(library: LibraryModel) { self.library = library }

    /// The one of this window, made when a pack first opens in it.
    static func of(_ library: LibraryModel) -> PackModel {
        if let model = library.kindStates[AIFileKind.pack.rawValue] as? PackModel { return model }
        let model = PackModel(library: library)
        library.kindStates[AIFileKind.pack.rawValue] = model
        return model
    }

    var workspace: Workspace { library.workspace() }

    // MARK: - Looking

    /// Shows a note. Again with the same words it only looks once more.
    func show(_ id: LibraryItemID, text: String) {
        if id != self.id {
            stopAsking()
            boards = [:]
            (self.id, seen, trouble, uses, shownFor, notice, isAsking, question) = (id, nil, nil, [], nil, nil, false, "")
        }
        path = library.basePath(of: id)
        self.text = text
        manifest = PackManifest(parsing: text) ?? PackManifest()
        if let shownFor, manifest.clientData, !manifest.lists(shownFor) { self.shownFor = nil }
        look()
        lookAtUses()
    }

    func look(after pause: Duration = .milliseconds(80)) {
        looking?.cancel()
        isLooking = true
        looking = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            await self?.lookNow()
        }
    }

    private func lookNow() async {
        guard let path else {
            (seen, trouble, isLooking) = (nil, "Only packs in your Context vault can be opened by an AI.", false)
            return
        }
        library.saveNow()
        let app = shownFor.flatMap { ClientApp.written($0) } ?? .unknown
        let context = env.context(workspace, app: app, agent: shownFor), reader = PackReader(assembler: env.assembler)
        do {
            var found = try await reader.look(at: path, context: context)
            for index in found.rows.indices {
                if let old = boards[found.rows[index].id], found.boards[found.rows[index].id] != nil { found.rows[index].thumb = old }
            }
            guard !Task.isCancelled else { return }
            (seen, trouble, isLooking) = (found, nil, false)
            for (row, url) in found.boards.sorted(by: { $0.key < $1.key }) {
                let image = await PackBoardThumb.make(url)
                guard !Task.isCancelled else { return }
                boards[row] = image.map { ReadingFromThumb(icon: .board, shape: .picture, images: [$0]) }
                if let thumb = boards[row], let index = seen?.rows.firstIndex(where: { $0.id == row }) { seen?.rows[index].thumb = thumb }
            }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            seen = nil
            isLooking = false
            trouble = switch error as? PackError {
            case .notAPack?: "This note is not a pack any more."
            default: "This pack is private, so no AI can open it. What is in it isn't counted."
            }
        }
    }

    private func lookAtUses() {
        guard let path else { return uses = [] }
        using?.cancel()
        let vault = workspace.vault, now = env.now()
        using = Task { [weak self] in
            let found = await Task.detached { PackReader.uses(of: path, in: vault, now: now) }.value
            guard !Task.isCancelled, let self, self.path == path else { return }
            if uses != found { uses = found }
        }
    }

    /// Files changed on disk. Only what the pack holds makes it look again.
    func hear(_ paths: [String]) {
        if paths.isEmpty || paths.contains(where: { $0.hasPrefix(".context/lookups") }) { lookAtUses() }
        guard paths.isEmpty || paths.contains(where: concerns) else { return }
        look(after: .milliseconds(300))
    }

    private func concerns(_ changed: String) -> Bool {
        guard !changed.hasPrefix(".") else { return false }
        if changed == path { return true }
        let isNote = changed.lowercased().hasSuffix(".md")
        return manifest.items.contains { item in
            if case .tag = item { return isNote }
            guard let path = item.path else { return false }
            // The file, the note with its marks beside it, or a folder above.
            return changed == path || changed == path + ".md" || path.hasPrefix(changed + "/")
        }
    }

    func show(for ai: String?) {
        shownFor = ai
        look(after: .zero)
    }

    // MARK: - What the screen says

    var rows: [ReadingFromRow] {
        if let seen { return seen.rows }
        // Not counted yet, or never: what the list says.
        return manifest.items.enumerated().map { index, item in
            ReadingFromRow(
                id: index, title: PackReader.title(item, in: workspace.vault), detail: "", cost: 0, tint: PackReader.tint(item),
                thumb: ReadingFromThumb(icon: PackReader.plainIcon(item)), leftOut: trouble == nil ? nil : "the pack is private")
        }
    }

    var total: Int { seen?.result.total ?? 0 }

    /// The heading of the note, or the name of its file.
    var name: String {
        let first = MarkdownDocument(parsing: text).body.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }
        if let first, first.hasPrefix("# "), case let title = first.dropFirst(2).trimmingCharacters(in: .whitespaces), !title.isEmpty { return title }
        return path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? "Pack"
    }

    private var most: PackItemResult? {
        guard let result = seen?.result else { return nil }
        let items = result.items.filter(\.isIncluded)
        guard items.count > 1, let most = items.max(by: { $0.tokens < $1.tokens }), most.tokens * 2 > result.total else { return nil }
        return most
    }

    /// "The two PDF pages are over half of it."
    var weight: String? {
        guard let most, let row = rows.first(where: { $0.id == most.index }) else { return nil }
        if case .file(let path, let pages?, _) = most.item, PackReader.ending(path) == "pdf" {
            let words = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
            switch pages.count {
            case 1: return "The PDF page is over half of it."
            case let count: return "The \(count <= words.count ? words[count - 1] : "\(count)") PDF pages are over half of it."
            }
        }
        return "\(row.title) is over half of it."
    }

    struct Saving: Equatable { var index: Int; var tokens: Int; var title: String }

    /// The one thing that saves most: a file's words without its pictures.
    var saving: Saving? {
        guard let items = seen?.result.items.filter({ $0.isIncluded && ($0.wordsOnlySaving ?? 0) > 0 }),
              let best = items.max(by: { ($0.wordsOnlySaving ?? 0) < ($1.wordsOnlySaving ?? 0) }), let tokens = best.wordsOnlySaving else { return nil }
        let many: Bool = if case .file(_, let pages?, _) = best.item { pages.count > 1 } else { false }
        let what = best.index == most?.index
            ? "Send \(many ? "their" : "its") words only"
            : "Send only the words of \(PackReader.title(best.item, in: workspace.vault))"
        return Saving(index: best.index, tokens: tokens, title: "\(what), save \(tokens.formatted())")
    }

    /// "2 things stay behind."
    var leftOut: String? {
        let count = rows.filter { $0.leftOut != nil }.count
        guard seen != nil, count > 0 else { return nil }
        return count == 1 ? "1 thing in the list is left out." : "\(count) things in the list are left out."
    }

    static let clientDataOn = "Only the AIs listed here can open this pack. Passwords and keys are blacked out before anything goes."
    static let clientDataOff = "Any AI you connect can open this pack. Passwords and keys are blacked out before anything goes."
    static let notALock = "An AI is known by the name its app gives. That tells them apart, but it is not a lock. The notes in the pack can still be read one by one."
    static let nobody = "No AI is listed yet, so none can open it."

    // MARK: - Changing it

    @discardableResult
    private func change(_ name: String, _ edit: (inout PackManifest) -> Void) -> Bool {
        guard library.selection == id else { return false }
        return library.change(name) { text in
            guard var pack = PackManifest(parsing: text) else { return text }
            let before = pack
            edit(&pack)
            return pack == before ? text : pack.writing(into: text)
        }
    }

    /// Whether the row still stands for the same thing in the note.
    private func item(_ index: Int) -> PackItem? { manifest.items.indices.contains(index) ? manifest.items[index] : nil }

    private func replace(_ index: Int, _ name: String, with new: PackItem?) {
        guard let old = item(index), old != new else { return }
        boards = [:]
        change(name) { pack in
            guard pack.items.indices.contains(index), pack.items[index] == old else { return }
            if let new { pack.items[index] = new } else { pack.items.remove(at: index) }
        }
    }

    func takeOut(_ index: Int) { replace(index, "Take Out", with: nil) }

    func sendWordsOnly(_ index: Int, _ isOn: Bool = true) {
        guard case .file(let path, let pages, _)? = item(index) else { return }
        replace(index, isOn ? "Send Words Only" : "Send Pictures Too", with: .file(path: path, pages: pages, wordsOnly: isOn))
    }

    func choosePages(_ index: Int) {
        guard case .file(let path, let pages, let wordsOnly)? = item(index) else { return }
        let window = library.editor.window, env = env
        Task { [weak self] in
            let now = pages.map { $0.map(String.init).joined(separator: ", ") } ?? ""
            guard let answer = await env.askPages((path as NSString).lastPathComponent, now, window), let self else { return }
            guard let list = Self.pages(answer) else { return notice = "Those are not page numbers. Write them as 3, 4 or 1-5." }
            guard item(index)?.path == path else { return }
            replace(index, "Choose Pages", with: .file(path: path, pages: list.isEmpty ? nil : list, wordsOnly: wordsOnly))
        }
    }

    /// "3, 4", "1-5 and 8". Empty for all of them, nil when it isn't pages.
    static func pages(_ text: String) -> [Int]? {
        var found: [Int] = []
        let parts = text.replacingOccurrences(of: "and", with: ",").replacingOccurrences(of: "–", with: "-").split(separator: ",")
        for part in parts.map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard ends.count <= 2, let first = ends.first ?? nil, let last = ends.last ?? nil, first >= 1, last >= first, last - first < 500 else { return nil }
            found += Array(first...last).filter { !found.contains($0) }
        }
        return found.count <= 500 ? found : nil
    }

    func open(_ index: Int) {
        guard let path = item(index)?.path else { return }
        guard let target = library.itemID(at: path) else { return notice = "It is not in your notes any more." }
        library.selection = target
    }

    // MARK: Adding

    func add(_ item: PackItem) {
        let isThere = manifest.items.contains { old in
            if case .tag(let a, _) = old, case .tag(let b, _) = item { return a.lowercased() == b.lowercased() }
            return old.path != nil && old.path == item.path
        }
        guard !isThere else { return notice = "That is already in the pack." }
        guard item.path == nil || item.path != path else { return notice = "A pack can't go into itself." }
        notice = nil
        change("Add to Pack") { $0.items.append(item) }
    }

    /// Files let go of over the page.
    func drop(_ files: [URL]) -> Bool {
        var kept: [PackItem] = [], outside = 0
        for file in files where file.isFileURL {
            if let path = workspace.vault.relativePath(of: file), !path.isEmpty, !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
                kept.append(Self.item(at: path, kind: library.listing.file(path)?.kind))
            } else { outside += 1 }
        }
        for item in kept { add(item) }
        if outside > 0 {
            notice = outside == 1 ? "That file is not in your Context vault. Put it there first, then drop it here." : "\(outside) of those files are not in your Context vault. Put them there first, then drop them here."
        }
        return !kept.isEmpty || outside > 0
    }

    nonisolated static func item(at path: String, kind: DocumentKind?) -> PackItem {
        let name = path.lowercased()
        switch kind {
        case .board?: return .board(path: path, region: nil)
        case .table?: return .table(path: path, query: nil)
        case .note?: return .note(path: path)
        case nil:
            if name.hasSuffix(".excalidraw") || name.hasSuffix(".excalidraw.md") { return .board(path: path, region: nil) }
            if name.hasSuffix(".md") { return .note(path: path) }
            if ["csv", "tsv", "sqlite", "sqlite3", "db"].contains(PackReader.ending(path)) { return .table(path: path, query: nil) }
            return .file(path: path, pages: nil, wordsOnly: false)
        default: return .file(path: path, pages: nil, wordsOnly: false)
        }
    }

    // MARK: Who may read it

    var isClientData: Bool {
        get { manifest.clientData }
        set { change(newValue ? "Mark as Client Data" : "Unmark Client Data") { $0.clientData = newValue } }
    }

    func list(_ ai: String) {
        guard let name = AgentName.clean(ai) else { return }
        guard !manifest.lists(name) else { return notice = "\(AgentLabel.title(name)) is already on the list." }
        notice = nil
        change("Add an AI") { $0.allowedAIs.append(ClientApp.written(name)?.listName ?? name) }
    }

    func unlist(_ ai: String) {
        if shownFor == ai { shownFor = nil }
        change("Take an AI Off") { pack in
            let one = PackManifest(allowedAIs: [ai])
            pack.allowedAIs.removeAll { one.lists($0) }
        }
    }

    /// AIs that Context has met or knows of and that are not on the list.
    var knownAIs: [String] {
        var found: [String] = []
        for name in ContextSettings.shared.ais.known.names + uses.map(\.agent) + ClientApp.table.map(\.listName)
        where !manifest.lists(name) && !PackManifest(allowedAIs: found).lists(name) { found.append(name) }
        return found.sorted { AgentLabel.title($0).localizedStandardCompare(AgentLabel.title($1)) == .orderedAscending }
    }

    // MARK: - Its name

    /// The heading of the note. A note that is named after it follows.
    func rename(to new: String) {
        let new = new.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces), old = name
        guard !new.isEmpty, new != old, let id, library.selection == id else { return }
        let file = path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        library.change("Rename") { text in
            let document = MarkdownDocument(parsing: text), body = document.body
            guard text.hasSuffix(body) else { return text }
            let head = String(text.dropLast(body.count))
            var lines = body.components(separatedBy: "\n")
            if let index = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }), lines[index].hasPrefix("# ") {
                lines[index] = "# " + new + (lines[index].hasSuffix("\r") ? "\r" : "")
                return head + lines.joined(separator: "\n")
            }
            return head + "# \(new)\n" + (body.isEmpty || body.hasPrefix("\n") ? "" : "\n") + body
        }
        if file == old, library.canRename { library.rename(id, to: new) }
    }

    // MARK: - Copying

    func copy() {
        guard let path else { return }
        let env = env, window = library.editor.window, name = name, isClientData = manifest.clientData
        notice = nil
        Task { [weak self] in
            if isClientData {
                guard await env.mayCopy(name, window) else { return }
            }
            guard let self else { return }
            library.saveNow()
            do {
                let pack = try await env.assembler.look(packPath: path, context: env.context(workspace, app: .wordsOnly))
                // Marked while it was being made: the question comes first.
                guard isClientData || !pack.clientData else { return notice = "This pack was marked Client data just now. Copy it again." }
                let copy = PackCopy(pack, name: name, in: workspace.vault)
                guard copy.missing.count < pack.items.count else { return notice = "There are no words in this pack to copy." }
                copy.put(on: env.pasteboard(), clientData: pack.clientData)
                notice = copy.told
            } catch { notice = "This pack is private, so it was not copied." }
        }
    }

    // MARK: - Trying a question

    /// Why there is nothing to try. Nil when there is.
    var cannotAsk: String? {
        if manifest.clientData { return "A Client data pack never goes to Context's own model, so there is no question to try." }
        return nil
    }

    var canAsk: Bool { cannotAsk == nil && seen?.result.items.contains(where: \.isIncluded) == true }

    func ask() {
        let words = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canAsk, !words.isEmpty, asking != .working, let path else { return }
        library.saveNow()
        let client = env.client()
        let asker = PackAsker(client: client, textGuard: ContextWindowController.textGuard(workspace.vault), assembler: env.assembler)
        let context = env.context(workspace), window = LargeJobWindowBox(library.editor.window)
        asking = .working
        let relay: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in
                guard let self, self.asked != nil else { return }
                self.asking = .answer(text, isDone: false)
            }
        }
        asked = Task { [weak self] in
            await LargeJobWindow.$current.withValue(window) {
                do {
                    let answer = try await asker.ask(words, of: path, in: context, onAnswer: relay)
                    guard !Task.isCancelled else { return }
                    self?.finish(answer.isEmpty ? .failed("The model sent no answer.", needsSettings: false) : .answer(answer, isDone: true))
                } catch is CancellationError {
                } catch let error as PackAsker.Refusal {
                    guard !Task.isCancelled else { return }
                    self?.finish(.failed(error.message, needsSettings: false))
                } catch let error as ModelError {
                    guard !Task.isCancelled else { return }
                    self?.finish(.failed(error.message, needsSettings: error == .missingKey || error == .unauthorized))
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.finish(.failed("The question could not be sent. Nothing was changed.", needsSettings: false))
                }
            }
        }
    }

    private func finish(_ stage: Asking) {
        asked = nil
        asking = stage
    }

    func stopAsking() {
        asked?.cancel()
        asked = nil
        asking = .ready
    }

    func closeQuestion() {
        stopAsking()
        isAsking = false
    }
}
