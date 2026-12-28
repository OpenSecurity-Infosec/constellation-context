import ContextDocuments
import ContextDomain
import ContextHarness
import ContextIndex
import ContextStore
import ContextVault
import Foundation
import Synchronization

/// Where the things about skills are that are not in the vault: the search
/// index, beside it the two small files that say when a skill was read and
/// which copies Context made, and Claude Code's own folder of skills.
struct SkillPlaces: Sendable {
    var index: URL
    var claude: URL
    var registry: DocumentRegistry = .context
    var hiddenList: HiddenList = .standard

    var uses: URL { SkillLedger.url(besideIndex: index) }
    var copies: URL { index.deletingLastPathComponent().appendingPathComponent("skillcopies.sqlite") }

    /// The person's own places, in the app itself and nowhere else: a test
    /// runs in another bundle, so it can't reach them by mistake.
    static var app: SkillPlaces? {
        guard Bundle.main.bundleIdentifier == "app.constellation.Context" else { return nil }
        return SkillPlaces(index: IndexStore.defaultDatabaseURL(), claude: ClaudeCodeSkillTarget.defaultRoot)
    }
}

/// The shelf of each base vault. Pages ask here, so none of them has to know
/// where anything is. Nil outside the app, and then a page shows only what
/// the file itself says.
@MainActor
enum SkillShelves {
    private static var made: [String: SkillShelf] = [:]

    static func shelf(for root: URL) -> SkillShelf? {
        let key = BaseVault(root: root).root.path
        if let shelf = made[key] { return shelf }
        guard let places = SkillPlaces.app else { return nil }
        // Another vault: the one before is let go of.
        made.values.forEach { $0.close() }
        made = [:]
        return open(root, places)
    }

    @discardableResult
    static func open(_ root: URL, _ places: SkillPlaces) -> SkillShelf {
        let shelf = SkillShelf(root: root, places: places)
        made[shelf.vault.root.path] = shelf
        return shelf
    }

    static func close(_ root: URL) { made.removeValue(forKey: BaseVault(root: root).root.path)?.close() }
}

/// One app in "On its own, it's in".
struct SkillCopyLine: Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    /// Nil when it could not be found out; then nothing is changed there.
    var state: CopyState?
    /// Context put this copy there. Only such a copy is ever taken away.
    var isOurs: Bool
    /// Why the copy over there can't be read, in words: a link, for one.
    /// There is nothing to compare then.
    var unreadable: String?

    var words: String {
        if let unreadable { return unreadable }
        return switch state {
        case .same: "same as here"
        case .behind: "one edit behind"
        case .gone: "not there"
        case .editedThere: "edited over there"
        case .bothEdited: isOurs ? "edited in both" : "a different one is there"
        case nil: "can\u{2019}t read"
        }
    }

    var look: ThemeToken {
        switch state {
        case .same: .good
        case .gone: .tertiary
        default: .live
        }
    }

    /// Where its switch stands, and nil for no switch: Context leaves a copy
    /// alone that is not its own or that somebody edited, so a switch there
    /// would do nothing. `canGo`: the skill may be given to an AI.
    func isOn(canGo: Bool) -> Bool? {
        switch state {
        case .gone: canGo ? false : nil
        case .same, .behind: isOurs ? true : nil
        default: nil
        }
    }

    var canCompare: Bool { unreadable == nil && (state == .editedThere || state == .bothEdited) }
}

/// Everything on a skill's page that is not in its file.
struct SkillCard: Equatable, Sendable {
    /// Other files in the skill's folder, relative to it.
    var files: [String] = []
    var moreFiles = 0
    /// Private, or on the person's list: no AI is given it.
    var isHidden = false
    var copies: [SkillCopyLine] = []
    var uses: [SkillUse] = []
    /// The notes in `uses` that are still there.
    var notesThere: Set<String> = []
    /// The names of all skills, to tell a link to one.
    var skills: Set<String> = []
}

/// What the finder says about a skill besides its file.
struct SkillStanding: Equatable, Sendable {
    /// The apps that have a copy.
    var copies: [SkillCopyLine]
    var usedThisMonth: Int
    var last: SkillUse?
}

/// The text of a skill here and in another app.
struct SkillSides: Equatable, Sendable {
    var here: String
    var there: String
    /// Other files in the folder that differ.
    var others: [String]
}

/// Reads and changes what is known about the skills of one vault. Every call
/// works away from the main thread; the notes themselves are changed only by
/// the page, through `Workspace`.
final class SkillShelf: Sendable {
    static let mostFiles = 12
    static let mostUses = 5

    let vault: BaseVault
    /// What the list of copies calls this vault: a hash, so no path is in it.
    private let vaultKey: String
    private let places: SkillPlaces
    private let reader: IndexReader
    /// One at a time, on a thread that may wait for the disk.
    private let queue = DispatchQueue(label: "context.skills", qos: .userInitiated)
    private let copier = Mutex<SkillCopies?>(nil)

    init(root: URL, places: SkillPlaces) {
        self.places = places
        vault = BaseVault(root: root, hiddenList: places.hiddenList)
        vaultKey = RefreshInput.hash(Data(vault.root.path.utf8))
        reader = IndexReader(databaseURL: places.index, vaultRoot: vault.root, registry: places.registry, hiddenList: places.hiddenList)
    }

    func close() { Task { [reader] in await reader.close() } }

    private func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result(catching: body)) }
        }
    }

    // MARK: - Reading

    /// `Skills/<folder>`
    private func folder(_ skill: String) -> URL { vault.url(forRelativePath: "Skills/" + skill) }

    func card(_ skill: String) async -> SkillCard {
        await (try? run { [self] in
            var card = SkillCard()
            let all = Self.files(in: folder(skill))
            (card.files, card.moreFiles) = (Array(all.prefix(Self.mostFiles)), max(0, all.count - Self.mostFiles))
            card.isHidden = isHidden(skill)
            card.copies = copyLines(skill)
            card.uses = uses { try $0.lately(skill: skill, limit: Self.mostUses) } ?? []
            card.notesThere = Set(card.uses.compactMap(\.note).filter { FileManager.default.fileExists(atPath: vault.url(forRelativePath: $0).path) })
            card.skills = Set((try? FileManager.default.contentsOfDirectory(atPath: vault.url(forRelativePath: "Skills").path)) ?? [])
            return card
        }) ?? SkillCard()
    }

    func standing(_ skill: String, now: Date = Date()) async -> SkillStanding {
        let month = Calendar.current.dateInterval(of: .month, for: now)?.start
        return await (try? run { [self] in
            SkillStanding(
                copies: copyLines(skill).filter { $0.state != .gone },
                usedThisMonth: uses { try $0.count(skill: skill, since: month) } ?? 0,
                last: uses { try $0.lastUse(of: skill) } ?? nil)
        }) ?? SkillStanding(copies: [], usedThisMonth: 0, last: nil)
    }

    /// Fail closed: one that can't be read is hidden.
    private func isHidden(_ skill: String) -> Bool {
        let file = folder(skill).appendingPathComponent("SKILL.md")
        guard let data = try? Data(contentsOf: file), let hidden = try? vault.hiddenFromAIs() else { return true }
        return hidden.hides(file, data)
    }

    private func isUsable(_ skill: String) -> Bool {
        guard let text = try? String(contentsOf: folder(skill).appendingPathComponent("SKILL.md"), encoding: .utf8) else { return false }
        return SkillFile(parsing: text)?.isValid(folder: skill) == true
    }

    /// What lies beside `SKILL.md`, with what is in folders there. No links,
    /// nothing hidden, and not without end.
    private static func files(in folder: URL) -> [String] {
        var found: [String] = []
        func look(_ url: URL, _ prefix: String, _ depth: Int) {
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() where !name.hasPrefix(".") && found.count < 500 {
                let one = url.appendingPathComponent(name)
                switch try? FileManager.default.attributesOfItem(atPath: one.path)[.type] as? FileAttributeType {
                case .typeRegular where prefix + name != "SKILL.md": found.append(prefix + name)
                case .typeDirectory where depth < 4: look(one, prefix + name + "/", depth + 1)
                default: break
                }
            }
        }
        look(folder, "", 0)
        return found
    }

    /// Nil without a list of uses, or with one that can't be read. Looking
    /// never makes the file.
    private func uses<T>(_ body: (SkillLedger) throws -> T) -> T? {
        guard FileManager.default.fileExists(atPath: places.uses.path), let ledger = try? SkillLedger(path: places.uses.path) else { return nil }
        defer { ledger.close() }
        return try? body(ledger)
    }

    // MARK: - Tags

    /// The skills that go to an AI with a note that has the right tag.
    func tagSkills() async -> [SkillEntry]? {
        try? await reader.skills(includePrivate: false).filter { $0.rule?.tags.isEmpty == false }
    }

    /// How many notes have exactly this tag, on the person's own screen.
    func notes(tagged tag: String) async -> (count: Int, isMore: Bool)? {
        guard let found = try? await reader.items(property: "tag", equals: tag, includePrivate: true, limit: IndexReader.mostTaggedNotes + 1) else { return nil }
        let notes = found.filter { $0.aiKind == nil }.count
        return (min(notes, IndexReader.mostTaggedNotes), notes > IndexReader.mostTaggedNotes)
    }

    // MARK: - Copies in other apps

    private func copies() throws -> SkillCopies {
        try copier.withLock { made in
            if let made { return made }
            let new = SkillCopies(
                ledger: try SkillCopyLedger(url: places.copies), targets: [ClaudeCodeSkillTarget(skillsRoot: places.claude)],
                hides: { [vault] file, data in
                    guard let hidden = try? vault.hiddenFromAIs() else { return true }
                    return data.map { hidden.hides(file, $0) } ?? hidden.hides(at: file)
                }, vault: vaultKey)
            made = new
            return new
        }
    }

    /// Who made a skill is written down nowhere, so each counts as brought in
    /// from outside: scripts in it need the person's yes, each time.
    private func source(_ skill: String, scripts: String? = nil) -> SkillSource {
        SkillSource(name: skill, folder: folder(skill), origin: .broughtIn, approvedScripts: scripts)
    }

    private func copyLines(_ skill: String) -> [SkillCopyLine] {
        guard let copies = try? copies() else {
            // A damaged list, or one of a newer Context: nothing is touched.
            return [SkillCopyLine(id: "claude-code", name: HarnessKind.claudeCode.displayName, state: nil, isOurs: false)]
        }
        return copies.rows(for: source(skill)).map { row in
            let record = try? copies.ledger.record(skill: skill, target: row.target)
            var line = SkillCopyLine(id: row.target, name: row.displayName, state: row.state, isOurs: record != nil)
            if line.canCompare, let there = copies.targets.first(where: { $0.id == row.target })?.folder(for: skill) { line.unreadable = Self.unreadable(there) }
            return line
        }
    }

    /// Nil for a copy that can be read. A skill that is a link to a folder
    /// elsewhere is somebody's own arrangement, and Context doesn't follow it.
    private static func unreadable(_ folder: URL) -> String? {
        do {
            _ = try SkillSnapshot.read(folder)
            return nil
        } catch SkillCopyError.containsLink {
            return (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path)) == nil ? "has a link in it" : "a link is there"
        } catch SkillCopyError.tooBig { return "too big to compare" } catch { return "can\u{2019}t read it" }
    }

    /// In how many apps each of these skills is, by Context's own list and
    /// what is really there. It waits for no copy that is being made: the
    /// finder asks for every answer it shows.
    func apps(with skills: [String]) async -> [String: Int] {
        guard !skills.isEmpty, FileManager.default.fileExists(atPath: places.copies.path), let copies = try? copies() else { return [:] }
        let wanted = Set(skills)
        return copies.targets.reduce(into: [:]) { counts, target in
            for record in (try? copies.ledger.records(target: target.id)) ?? [] where wanted.contains(record.skill) {
                guard let folder = target.folder(for: record.skill), FileManager.default.fileExists(atPath: folder.appendingPathComponent("SKILL.md").path) else { continue }
                counts[record.skill, default: 0] += 1
            }
        }
    }

    /// Puts a copy there, or brings one that is behind up to date. An edit
    /// made over there is never written over. `scripts` is the fingerprint the
    /// person said yes to.
    func put(_ skill: String, in app: String, scripts: String? = nil) async throws {
        try await run { [self] in
            guard isUsable(skill) else { throw SkillPageError.notRight }
            let copies = try copies()
            try copies.setEnabled(app, true)
            _ = try copies.update(source(skill, scripts: scripts), target: app)
        }
        await tellRefresh(skill)
    }

    /// A yes to a script changes no file here, so the job that keeps the
    /// copies hears of it from here.
    private func tellRefresh(_ skill: String) async {
        await MainActor.run { RefreshCenter.current?.heard(["Skills/" + skill]) }
    }

    /// One of the copies Context made from this vault, with a mark that is
    /// another one when the skill here changes, or whether an AI may see it.
    struct OwnCopy: Sendable {
        var skill: String
        var app: String
        var state: CopyState?
        var mark: String
        /// It is behind, and has scripts the person has not said yes to.
        var waitsForYes: Bool
        /// It is behind, and nothing seems to be in the way of bringing it up.
        var canBringUp = false
    }

    /// Looking never makes the list of copies.
    private var hasList: Bool { FileManager.default.fileExists(atPath: places.copies.path) }

    /// Also true when that can't be found out: then the job says so.
    func hasOwnCopies() async -> Bool {
        (try? await run { [self] in try hasList && !ownRecords(copies()).isEmpty }) ?? true
    }

    /// The list is one for all vaults, and a skill of the same name can be in
    /// two of them. A copy from another vault is left alone, and so is one from
    /// before the vault was written down, until the person updates it once.
    private func ownRecords(_ copies: SkillCopies) throws -> [SkillCopyLedger.Record] {
        try copies.targets.flatMap { try copies.ledger.isEnabled($0.id) ? copies.ledger.records(target: $0.id) : [] }.filter { $0.vault == vaultKey }
    }

    /// Every copy Context made from this vault, in apps that are switched on.
    func ownCopies() async throws -> [OwnCopy] {
        try await run { [self] in
            guard hasList else { return [] }
            let copies = try copies()
            return try ownRecords(copies).map { record in
                let source = source(record.skill), state = copies.rows(for: source).first { $0.target == record.target }?.state
                let here = try? SkillSnapshot.read(source.folder), isHidden = isHidden(record.skill)
                let isFree = state == .behind && !isHidden && isUsable(record.skill), hasScripts = here?.scripts.isEmpty == false
                return OwnCopy(
                    skill: record.skill, app: record.target, state: state, mark: (here?.fingerprint ?? "unreadable") + (isHidden ? " hidden" : ""),
                    waitsForYes: isFree && hasScripts, canBringUp: isFree && !hasScripts)
            }
        }
    }

    /// Brings a copy that is behind up to date, and touches no other: not one
    /// that was edited over there, and not one that was taken away.
    func bringUp(_ copy: OwnCopy) async throws -> Bool {
        try await run { [self] in
            guard isUsable(copy.skill) else { return false }
            let copies = try copies(), source = source(copy.skill)
            guard try copies.ledger.record(skill: copy.skill, target: copy.app)?.vault == vaultKey else { return false }
            guard let row = copies.rows(for: source).first(where: { $0.target == copy.app }), row.canUpdate else { return false }
            return try copies.update(source, target: copy.app) == .updated
        }
    }

    /// False when the copy stays, because somebody edited it.
    func takeAway(_ skill: String, from app: String) async throws -> Bool {
        let isGone = try await run { [self] in try copies().remove(skill, target: app) }
        await tellRefresh(skill)
        return isGone
    }

    /// Both texts, for the person to choose from.
    func sides(_ skill: String, _ app: String) async throws -> SkillSides {
        try await run { [self] in
            let copies = try copies()
            return SkillSides(
                here: try Self.text(folder(skill)), there: try text(of: skill, in: app, copies),
                others: try copies.differences(for: source(skill), target: app).filter { $0 != "SKILL.md" })
        }
    }

    private func text(of skill: String, in app: String, _ copies: SkillCopies) throws -> String {
        guard let folder = copies.targets.first(where: { $0.id == app })?.folder(for: skill) else { throw SkillCopyError.unknownTarget(app) }
        do { return try Self.text(folder) } catch { throw SkillPageError.cantReadThere }
    }

    private static func text(_ folder: URL) throws -> String {
        guard let file = try SkillSnapshot.read(folder).files.first(where: { $0.path == "SKILL.md" }),
              let text = String(data: file.data, encoding: .utf8) else { throw SkillCopyError.unreadable }
        return text
    }

    /// The person has seen both and chosen: what is here goes there. The copy
    /// that was there is kept aside first. `seen` is the text over there that
    /// was on screen: one that was edited since is not touched.
    func settle(_ skill: String, _ app: String, seen: String, scripts: String? = nil) async throws {
        try await run { [self] in
            guard isUsable(skill) else { throw SkillPageError.notRight }
            let copies = try copies(), source = source(skill, scripts: scripts)
            guard try text(of: skill, in: app, copies) == seen else { throw SkillCopyError.changedMeanwhile }
            try copies.setEnabled(app, true)
            if copies.rows(for: source).first(where: { $0.target == app })?.state == .same {
                _ = try copies.update(source, target: app)
            } else {
                _ = try copies.replaceThere(source, target: app, confirmed: true)
            }
        }
        await tellRefresh(skill)
    }

    /// The scripts a skill has and their fingerprint, to ask about.
    func scripts(_ skill: String) async throws -> (names: [String], fingerprint: String) {
        try await run { [self] in
            let here = try SkillSnapshot.read(folder(skill))
            return (here.scripts, here.scriptsFingerprint)
        }
    }
}

enum SkillPageError: Error, Equatable {
    /// The file is not right by the skill format, so no app would take it.
    case notRight
    /// The copy over there can't be read any more.
    case cantReadThere
}
