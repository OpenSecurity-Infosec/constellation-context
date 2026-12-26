import ContextDomain
import ContextVault
import Foundation

/// "No AI ever sees" on the AIs tab. The person's list holds tags and folders
/// of the vault; `HiddenFromAIs` enforces it everywhere, from the settings file.
extension SettingsPanelModel {
    /// What the row asks of the disk. Tests give their own folder.
    struct HiddenListPlace {
        var vault: @MainActor () -> BaseVault? = { nil }
        /// The list as everything else reads it now. Nil when it can't be read.
        var saved: (@MainActor () -> [HiddenFromAIs.Entry]?)?
    }

    /// One thing in the list.
    struct HiddenRow: Identifiable, Equatable {
        /// As it is stored.
        let line: String
        /// Nil when nobody can tell what it means.
        let entry: HiddenFromAIs.Entry?
        /// `#client`, or a folder's name.
        let title: String
        let spoken: String
        /// `#private` always counts, so it can't be taken out.
        var isFixed = false
        /// A folder that isn't in the vault any more.
        var isMissing = false
        var id: String { line }
    }

    nonisolated private static let fixedRow = HiddenRow(
        line: "#private", entry: .tag("private"), title: "#private", spoken: "Tag private, always hidden", isFixed: true)

    /// False when the saved list can't be read. AIs get nothing until the
    /// person says what is right.
    var knowsHiddenList: Bool { settings.ais.knowsWhatNoAISees }

    /// While the saved list can't be read, the person puts it together here,
    /// and nothing counts before `useHiddenList`.
    private var hiddenLines: [String] {
        knowsHiddenList ? settings.ais.noAIEverSees : unsavedHiddenLines ?? settings.ais.noAIEverSees
    }

    var hiddenRows: [HiddenRow] {
        var seen: Set<String> = []
        let entries = hiddenLines.filter { !$0.allSatisfy(\.isWhitespace) && seen.insert($0).inserted }
            .map { (line: $0, entry: HiddenFromAIs.Entry($0)) }
        /// Two folders of one name also say which folder they are in.
        func name(_ path: String) -> String {
            let parts = path.split(separator: "/").map(String.init)
            guard let last = parts.last else { return "The whole vault" }
            let isTwice = entries.contains {
                guard case .folder(let other) = $0.entry, other != path else { return false }
                return other.split(separator: "/").last.map(String.init) == last
            }
            return isTwice && parts.count > 1 ? "\(last)/ in \(parts[parts.count - 2])" : last + "/"
        }
        return [Self.fixedRow] + entries.compactMap { line, entry in
            switch entry {
            case .tag(let tag):
                if Self.fixedRow.entry?.isSame(as: .tag(tag)) == true { return nil }
                return HiddenRow(line: line, entry: entry, title: "#" + tag, spoken: "Tag \(tag)")
            case .folder(let path):
                let isMissing = missingHiddenFolders.contains(path)
                let spoken = "Folder " + name(path).replacingOccurrences(of: "/", with: "")
                return HiddenRow(
                    line: line, entry: entry, title: name(path), spoken: spoken + (isMissing ? ", not in the vault any more" : ""),
                    isMissing: isMissing)
            case nil:
                return HiddenRow(line: line, entry: nil, title: line, spoken: "\(line), not understood")
            }
        }
    }

    /// Why AIs get nothing at all now, if that is so, and what to do.
    var hiddenProblem: String? {
        if !knowsHiddenList {
            return "Context couldn't read what was listed here, so AIs get nothing at all for now. Add what is missing, then press Use This List."
        }
        let rows = hiddenRows
        if let row = rows.first(where: { $0.entry == nil }) {
            return "Context can't tell what “\(row.title)” means, so AIs get nothing at all for now. Remove it, and add it again as a tag or a folder."
        }
        if let row = rows.first(where: \.isMissing) {
            return "“\(row.title)” isn't in your vault any more. It may only have a new name, so AIs get nothing at all for now. Remove it, or add the folder again."
        }
        return nil
    }

    /// The list was changed in the file, and the store has it by now.
    func refreshHiddenListFromStore() {
        settings = store.get()
        refreshHiddenList()
    }

    /// Looks for the listed folders again.
    func refreshHiddenList() {
        if knowsHiddenList { unsavedHiddenLines = nil }
        guard let vault = hiddenPlace.vault() else { return missingHiddenFolders = [] }
        missingHiddenFolders = Set(hiddenLines.compactMap {
            guard case .folder(let path)? = HiddenFromAIs.Entry($0), !HiddenFromAIs.Entry.folder(path).isThere(in: vault) else { return nil }
            return path
        })
    }

    // MARK: - Changing it

    /// False, with one plain line, when it isn't a tag or is listed already.
    @discardableResult
    func addHiddenTag(_ raw: String) -> Bool {
        let typed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .tag(let tag)? = HiddenFromAIs.Entry(typed.hasPrefix("#") ? typed : "#" + typed) else {
            hiddenError = "A tag is one word, like #client."
            return false
        }
        guard addHidden(.tag(tag)) else { return false }
        hiddenTagDraft = ""
        return true
    }

    /// False, with one plain line, when no folder of the vault is meant.
    @discardableResult
    func addHiddenFolder(_ url: URL) -> Bool {
        guard let vault = hiddenPlace.vault(), let entry = HiddenFromAIs.Entry(folder: url, in: vault) else {
            hiddenError = "Choose a folder inside your vault."
            return false
        }
        return addHidden(entry)
    }

    private func addHidden(_ entry: HiddenFromAIs.Entry) -> Bool {
        guard !hiddenRows.contains(where: { $0.entry?.isSame(as: entry) == true }) else {
            hiddenError = "That is already listed."
            return false
        }
        let title = switch entry {
        case .tag(let tag): "#" + tag
        case .folder(let path): path.split(separator: "/").last.map { $0 + "/" } ?? path
        }
        putHidden(entry.stored, at: hiddenLines.count, "Add \(title)")
        return true
    }

    func removeHidden(_ row: HiddenRow) {
        guard !row.isFixed else { return }
        takeHidden(row.line, "Remove \(row.title)")
    }

    /// The list on screen is right, and counts from now on.
    func useHiddenList() {
        guard !knowsHiddenList else { return }
        swapHiddenList(nil, lines: hiddenLines)
    }

    // Undo takes back the one change, and not what else was hidden since.

    private func putHidden(_ line: String, at place: Int, _ action: String) {
        guard !hiddenLines.contains(line) else { return }
        changeHidden { $0.insert(line, at: min(place, $0.count)) }
        registerHiddenUndo(action) { $0.takeHidden(line, action) }
    }

    private func takeHidden(_ line: String, _ action: String) {
        guard let place = hiddenLines.firstIndex(of: line) else { return }
        changeHidden { $0.removeAll { $0 == line } }
        registerHiddenUndo(action) { $0.putHidden(line, at: place, action) }
    }

    /// `saved` is the list as it was, unreadable as it was. Nil saves `lines`.
    private func swapHiddenList(_ saved: AIsSettings.SavedList?, lines: [String]) {
        let before = store.get().ais.savedList
        store.update { current in
            if let saved { current.ais.savedList = saved } else { current.ais.noAIEverSees = lines }
        }
        unsavedHiddenLines = saved == nil ? nil : lines
        wroteHiddenList()
        registerHiddenUndo("Use This List") { $0.swapHiddenList(saved == nil ? before : nil, lines: lines) }
    }

    private func changeHidden(_ change: (inout [String]) -> Void) {
        hiddenError = nil
        guard knowsHiddenList else {
            var lines = hiddenLines
            change(&lines)
            unsavedHiddenLines = lines
            return refreshHiddenList()
        }
        store.update { change(&$0.ais.noAIEverSees) }
        wroteHiddenList()
    }

    /// Everything reads the list from the file, so what goes by it is made
    /// again only when the file is written.
    private func wroteHiddenList() {
        hiddenError = nil
        settings = store.get()
        store.write()
        refreshHiddenList()
        if knowsHiddenList, let saved = hiddenPlace.saved, saved() != settings.ais.noAIEverSees.compactMap(HiddenFromAIs.Entry.init) {
            hiddenError = "This couldn't be saved, so it doesn't count yet."
        }
        relayers.hiddenListChanged()
    }

    private func registerHiddenUndo(_ action: String, _ undo: @escaping @MainActor (SettingsPanelModel) -> Void) {
        undoManager.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { undo(model) } }
        undoManager.setActionName(action)
    }
}

/// Tells the live app that the list was saved, or changed in the file.
@MainActor
enum HiddenListRelayer {
    static var changed: () -> Void = {}
    /// The panel on screen, for a change it didn't make.
    static weak var panel: SettingsPanelModel?
}

/// Hears when something else changes the list in the settings file, such as an
/// editor. The app holds its settings in memory, and its next save would
/// quietly put the old list back.
@MainActor
final class HiddenListWatcher {
    private let url: URL
    private let changed: () -> Void
    /// A save by most programs puts a new file in the old one's place, which
    /// only the folder notices. Some write into the file itself.
    private var folder: (any DispatchSourceFileSystemObject)?
    private var file: (any DispatchSourceFileSystemObject)?
    private var last: AIsSettings.SavedList

    init(url: URL, changed: @escaping () -> Void) {
        (self.url, self.changed) = (url, changed)
        last = ContextSettings.load(from: url).ais.savedList
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = watch(folder)
        file = watch(url)
    }

    deinit {
        folder?.cancel()
        file?.cancel()
    }

    private func watch(_ url: URL) -> (any DispatchSourceFileSystemObject)? {
        let descriptor = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.look() } }
        source.setCancelHandler { close(descriptor) }
        source.activate()
        return source
    }

    private func look() {
        file?.cancel()
        file = watch(url)
        let now = ContextSettings.load(from: url).ais.savedList
        guard now != last else { return }
        last = now
        changed()
    }

    /// The list from the file into the settings in memory, and nothing else.
    /// True when it was another one. A list that can't be read there takes
    /// nothing away: what was listed until now stays, waiting for the person.
    static func adopt(from url: URL, into settings: inout ContextSettings) -> Bool {
        let file = ContextSettings.load(from: url).ais, before = settings.ais.savedList
        if file.knowsWhatNoAISees || Set(file.noAIEverSees).isSuperset(of: settings.ais.noAIEverSees) {
            guard file.savedList != before else { return false }
            settings.ais.savedList = file.savedList
        } else {
            settings.ais.holdNoAIListInDoubt(adding: file.noAIEverSees)
        }
        return settings.ais.savedList != before
    }
}
