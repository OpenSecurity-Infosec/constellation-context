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
    /// What the engine last counted. The list may have changed since.
    private(set) var seen: PackSeen?
    /// The list as the note has it now, each with what is known of it.
    private(set) var rows: [ReadingFromRow] = []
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
    /// Asked for while there is no asking it: the reason shows.
    private(set) var saysWhyNot = false
    var question = ""
    private(set) var asking = Asking.ready

    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var using: Task<Void, Never>?
    @ObservationIgnored private var asked: Task<Void, Never>?
    @ObservationIgnored private var boards: [String: ReadingFromThumb] = [:]
    /// What was counted for each row. Nil when it changed since.
    @ObservationIgnored private var counts: [PackItemResult?] = []
    @ObservationIgnored private var naming: Naming?
    /// Only the heading was typed: nothing to count again.
    @ObservationIgnored private var headingOnly: String?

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
            settleName()
            stopAsking()
            boards = [:]
            (self.id, seen, trouble, uses, shownFor, notice, isAsking, question) = (id, nil, nil, [], nil, nil, false, "")
            saysWhyNot = false
        }
        path = library.basePath(of: id)
        self.text = text
        manifest = PackManifest(parsing: text) ?? PackManifest()
        if cannotAsk == nil { saysWhyNot = false }
        if let shownFor, manifest.clientData, !manifest.lists(shownFor) { self.shownFor = nil }
        arrange()
        defer { headingOnly = nil }
        if headingOnly == text { return }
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
            return arrange()
        }
        library.saveNow()
        let app = shownFor.flatMap { ClientApp.written($0) } ?? .unknown
        let context = env.context(workspace, app: app, agent: shownFor), reader = PackReader(assembler: env.assembler)
        do {
            var found = try await reader.look(at: path, context: context)
            for index in found.rows.indices {
                if let path = found.rows[index].item?.path, found.boards[path] != nil, let old = boards[path] { found.rows[index].thumb = old }
            }
            guard !Task.isCancelled else { return }
            (seen, trouble, isLooking) = (found, nil, false)
            arrange()
            for (path, url) in found.boards.sorted(by: { $0.key < $1.key }) {
                let image = await PackBoardThumb.make(url)
                guard !Task.isCancelled else { return }
                boards[path] = image.map { ReadingFromThumb(icon: .board, shape: .picture, images: [$0]) }
                guard let thumb = boards[path], let all = seen?.rows else { continue }
                for index in all.indices where all[index].item?.path == path { seen?.rows[index].thumb = thumb }
                arrange()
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
            arrange()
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

    /// Puts what was counted beside the list as it is now. What was taken out
    /// is gone at once, and what came or changed says that it is being counted.
    private func arrange() {
        let items = manifest.items
        var free = seen.map { Array(zip($0.result.items, $0.rows)) } ?? []
        var made = [ReadingFromRow?](repeating: nil, count: items.count), known = [PackItemResult?](repeating: nil, count: items.count)
        for (index, item) in items.enumerated() {
            guard let at = free.firstIndex(where: { $0.0.item == item }) else { continue }
            let (result, row) = free.remove(at: at)
            (made[index], known[index]) = (row, result)
            made[index]?.id = index
        }
        for (index, item) in items.enumerated() where made[index] == nil {
            var row = ReadingFromRow(
                id: index, item: item, title: PackReader.title(item, in: workspace.vault), detail: seen == nil ? "" : "counting…", cost: 0,
                tint: PackReader.tint(item), thumb: ReadingFromThumb(icon: PackReader.plainIcon(item)),
                leftOut: trouble == nil ? nil : "the pack is private", isCounted: false)
            // Another part of the same file: its old price until the new one.
            if let path = item.path, let at = free.firstIndex(where: { $0.0.item.path == path }) {
                let old = free.remove(at: at).1
                (row.cost, row.thumb) = (old.leftOut == nil ? old.cost : 0, old.thumb)
            }
            made[index] = row
        }
        counts = known
        let now = made.compactMap(\.self)
        if now != rows { rows = now }
    }

    /// The sum of the rows, which is the engine's own sum once all are counted.
    var total: Int { rows.reduce(0) { $0 + ($1.leftOut == nil ? $1.cost : 0) } }

    /// Something changed, so the sum is not the last word yet.
    var isRecounting: Bool { seen != nil && rows.contains { !$0.isCounted } }

    /// The heading of the note, or the name of its file.
    var name: String {
        let first = MarkdownDocument(parsing: text).body.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }
        if let first, first.hasPrefix("# "), case let title = first.dropFirst(2).trimmingCharacters(in: .whitespaces), !title.isEmpty { return title }
        return path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? "Pack"
    }

    private var most: ReadingFromRow? {
        guard seen != nil else { return nil }
        let going = rows.filter { $0.leftOut == nil }
        guard going.count > 1, let most = going.max(by: { $0.cost < $1.cost }), most.isCounted, most.cost * 2 > total else { return nil }
        return most
    }

    /// "The two PDF pages are over half of it."
    var weight: String? {
        guard let most else { return nil }
        if case .file(let path, let pages?, _)? = most.item, PackReader.ending(path) == "pdf" {
            let words = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
            switch pages.count {
            case 1: return "The PDF page is over half of it."
            case let count: return "The \(count <= words.count ? words[count - 1] : "\(count)") PDF pages are over half of it."
            }
        }
        return "\(most.title) is over half of it."
    }

    struct Saving: Equatable { var row: ReadingFromRow; var tokens: Int; var title: String }

    /// The one thing that saves most: a file's words without its pictures.
    var saving: Saving? {
        let offers = zip(rows, counts).compactMap { row, count -> (row: ReadingFromRow, tokens: Int)? in
            guard let count, count.isIncluded, let tokens = count.wordsOnlySaving, tokens > 0 else { return nil }
            return (row, tokens)
        }
        guard let best = offers.max(by: { $0.tokens < $1.tokens }) else { return nil }
        let many: Bool = if case .file(_, let pages?, _)? = best.row.item { pages.count > 1 } else { false }
        let what = best.row.id == most?.id ? "Send \(many ? "their" : "its") words only" : "Send only the words of \(best.row.title)"
        return Saving(row: best.row, tokens: best.tokens, title: "\(what), save \(best.tokens.formatted())")
    }

    /// "2 things stay behind."
    var leftOut: String? {
        let count = rows.filter { $0.leftOut != nil }.count
        guard seen != nil, count > 0 else { return nil }
        return count == 1 ? "1 thing in the list is left out." : "\(count) things in the list are left out."
    }

    static let clientDataOn = "Only the AIs listed here can open this pack. It goes by the name each one gives, so it is not a lock, and the notes in it can still be read one by one. Passwords and keys are blacked out."
    static let clientDataOff = "Any AI you connect can open this pack. Passwords and keys are blacked out before anything goes."
    static let nobody = "No AI is listed yet, so none can open it."

    // MARK: - Changing it

    @discardableResult
    private func change(_ name: String, _ edit: (inout PackManifest) -> Void) -> Bool {
        guard let id, library.selection == id else { return false }
        settleName()
        let isChanged = library.change(name) { text in
            guard var pack = PackManifest(parsing: text) else { return text }
            let before = pack
            edit(&pack)
            return pack == before ? text : pack.writing(into: text)
        }
        // The list on the screen is the new one before the next click.
        if isChanged { show(id, text: library.text) }
        return isChanged
    }

    /// Changes the thing the row stands for, wherever it is in the list by now.
    private func replace(_ row: ReadingFromRow, _ name: String, with new: PackItem?) {
        guard let old = row.item, old != new else { return }
        var isThere = false
        change(name) { pack in
            let isInPlace = pack.items.indices.contains(row.id) && pack.items[row.id] == old
            guard let index = isInPlace ? row.id : pack.items.firstIndex(of: old) else { return }
            isThere = true
            if let new { pack.items[index] = new } else { pack.items.remove(at: index) }
        }
        if !isThere { notice = "\(row.title) changed or left the list a moment ago, so nothing was done." }
    }

    func takeOut(_ row: ReadingFromRow) { replace(row, "Take Out", with: nil) }

    func sendWordsOnly(_ row: ReadingFromRow, _ isOn: Bool = true) {
        guard case .file(let path, let pages, _)? = row.item else { return }
        replace(row, isOn ? "Send Words Only" : "Send Pictures Too", with: .file(path: path, pages: pages, wordsOnly: isOn))
    }

    func choosePages(_ row: ReadingFromRow) {
        guard case .file(let path, let pages, let wordsOnly)? = row.item else { return }
        let window = library.editor.window, env = env
        Task { [weak self] in
            let now = pages.map { $0.map(String.init).joined(separator: ", ") } ?? ""
            guard let answer = await env.askPages((path as NSString).lastPathComponent, now, window), let self else { return }
            guard let list = Self.pages(answer) else { return notice = "Those are not page numbers. Write them as 3, 4 or 1-5." }
            replace(row, "Choose Pages", with: .file(path: path, pages: list.isEmpty ? nil : list, wordsOnly: wordsOnly))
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

    func open(_ row: ReadingFromRow) {
        guard let path = row.item?.path else { return }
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

    /// A name being typed. The heading takes each letter, as every note does, so
    /// nothing is lost however the person leaves. The file follows at the end.
    private struct Naming {
        var id: LibraryItemID
        var file: String?
        var was: String
        var now: String
        var before: String
        var after: String
    }

    static func oneLine(_ name: String) -> String {
        name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// The name field says `new`. An empty one keeps the name it had.
    func type(name new: String, for id: LibraryItemID?) {
        guard let id, id == self.id, library.selection == id, library.editor.note == id else { return }
        let before = library.editor.text
        var naming = naming ?? Naming(
            id: id, file: path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }, was: name, now: name, before: before, after: before)
        let typed = Self.oneLine(new)
        naming.now = typed.isEmpty ? naming.was : typed
        guard naming.now != name else { return }
        // Back to the old name: just as it was, also when it had no heading.
        let isBack = naming.now == naming.was && before == naming.after
        library.editor.typed(isBack ? naming.before : Self.text(before, named: naming.now))
        naming.after = library.editor.text
        self.naming = naming
        headingOnly = naming.after
        text = naming.after
    }

    /// The name is done: one undo for all of it, and a file that was named
    /// after the heading is renamed with it. Also after leaving the pack.
    func settleName() {
        guard let done = naming else { return }
        naming = nil
        guard done.now != done.was else { return }
        library.saveNow()
        library.canTakeBack("Rename", in: done.id, from: done.after, to: done.before)
        if done.file == done.was, Self.canRename(done.id) { library.rename(done.id, to: done.now) }
        guard done.id == id else { return }
        path = library.basePath(of: done.id)
        look() // Its words may say something about who may read it.
        lookAtUses()
    }

    /// Esc: the name it had.
    func cancelName() {
        guard let naming else { return }
        type(name: naming.was, for: naming.id)
        settleName()
    }

    func rename(to new: String) {
        type(name: new, for: id)
        settleName()
    }

    private static func canRename(_ id: LibraryItemID) -> Bool {
        switch id {
        case .doc: true
        case .note(.project, _): false
        case .note: true
        default: false
        }
    }

    /// The note with this heading, and all else as it was.
    private static func text(_ text: String, named new: String) -> String {
        let body = MarkdownDocument(parsing: text).body
        guard text.hasSuffix(body) else { return text }
        let head = String(text.dropLast(body.count))
        var lines = body.components(separatedBy: "\n")
        if let index = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }), lines[index].hasPrefix("# ") {
            lines[index] = "# " + new + (lines[index].hasSuffix("\r") ? "\r" : "")
            return head + lines.joined(separator: "\n")
        }
        return head + "# \(new)\n" + (body.isEmpty || body.hasPrefix("\n") ? "" : "\n") + body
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
        if manifest.clientData { return "A question goes to Context's own model, and a Client data pack never does. Ask one of the AIs on its list." }
        return nil
    }

    /// Something in it goes along.
    var holdsAnything: Bool { seen?.result.items.contains(where: \.isIncluded) == true && !rows.isEmpty }
    var canAsk: Bool { cannotAsk == nil && holdsAnything }

    /// The button: the question, or why there is none.
    func tryQuestion() {
        if cannotAsk != nil { saysWhyNot = true } else if isAsking { closeQuestion() } else { isAsking = true }
    }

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
