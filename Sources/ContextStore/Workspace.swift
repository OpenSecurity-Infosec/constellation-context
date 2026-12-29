import ContextDomain
import ContextVault
import Foundation

/// Every change to notes, pads, and projects, as one typed value. The
/// overlay, AI actions, and automation all go through `Workspace.apply`
/// so there is exactly one mutation path (AGENTS.md).
public enum ContextCommand: Equatable, Sendable {
    case createNote(Pad, text: String)
    case renameNote(Pad, id: UUID, name: String)
    case openDailyNote(date: Date, timeZone: TimeZone)
    case createFromTemplate(String, date: Date, timeZone: TimeZone)
    /// Saves now. Use for discrete edits (commands, AI, checklist taps).
    /// Unsaved typing is joined in, or it throws `changedSince`.
    case setText(Pad, id: UUID, text: String)
    /// Keystroke path: memory now, disk on the next flush.
    case stageText(Pad, id: UUID, text: String)
    case append(Pad, id: UUID, text: String)
    /// Replaces a character range (UTF-16, as NSTextView reports it).
    case replace(Pad, id: UUID, range: NSRange, with: String)
    case trash(Pad, id: UUID)
    /// Preserve unsaved typing in the Void before leaving this vault.
    case recoverTrashedNote(Pad, id: UUID)
    case restore(Pad, id: UUID)
    case restoreMany(Pad, ids: [UUID], now: Date)
    case destroy(Pad, id: UUID)
    case createProject(name: String)
    case captureClip(text: String)
    /// Copies a file into the project's `docs/`.
    case addDocument(project: String, file: URL)
    /// Saves a text file in the project's `docs/`. `base` is what the file
    /// said when `text` was made from it. Whatever another program wrote since
    /// is joined in, and what can't be is kept in a copy beside it.
    case writeDocument(project: String, fileName: String, text: String, base: String? = nil)
    /// Moves a `docs/` file to the vault trash.
    case renameDocument(project: String, fileName: String, name: String)
    case removeDocument(project: String, fileName: String)
    /// Brings it back from the vault trash. `trashed` is its name there, as
    /// `removeDocument` gave it.
    case restoreDocument(project: String, trashed: String)
    case attachReference(project: String, ProjectReference)
    case detachReference(project: String, VaultNoteRef)
    case setHarness(project: String, HarnessKind, enabled: Bool)
    case setRouterSync(project: String, enabled: Bool)
    /// Which parts of a file AIs may read.
    case companion(CompanionCommand)
    /// What an AI may ask for, and what the person decides about it (Turns/).
    case agent(AgentCommand)
    /// `seen` is what the person had on screen when they pressed: the state of
    /// each change. If a note the command touches has anything else in the turn
    /// by now, nothing happens and it throws `somethingNew`.
    case turn(TurnCommand, seen: [Int: AgentChange.State]? = nil)
    /// One property of one note's front matter (Properties/).
    case property(PropertyCommand)
    /// A checkbox line handed to an AI, and its answer (HandedLines/).
    case handedLine(HandedLineCommand)
    /// What dropping one thing on another makes (Drop/).
    case drop(DropCommand)
    /// Copies of notes that an AI may change as it likes, and taking pieces of
    /// one over (Copies/).
    case copy(CopyCommand)
}

public enum CommandResult: Equatable, Sendable {
    case note(UUID)
    case restored(NoteStore.BulkRestoreResult)
    case project(String)
    /// A `docs/` file's name after it moved, in `docs/` or in the trash.
    case document(project: String, fileName: String)
    case companion(CompanionSaved)
    case agent(AgentReply)
    case turn(TurnReport)
    case handedLine(HandedLineReply)
    /// A new row of a table of notes, vault-relative (`PropertyCommand.create`).
    case row(path: String)
    /// A cell changed (`PropertyCommand.set`): the note, the key as the file
    /// spells it, and what puts it back: `.set(path:, key:, value: before)`
    /// (`.remove` when the key was new). Also the undo step for a note that is
    /// not open in a pad.
    case changed(path: String, key: String, before: PropertyValue)
    /// New rows made from one photo (`DropCommand.addRows`).
    case rows(DroppedRows)
    /// Pieces of a copy went into their note, or out again (`CopyCommand`).
    case taken(CopyTaken)
    case none
}

public enum WorkspaceError: Error, Equatable, Sendable {
    case noSuchNote
    case badRange
    case badProjectName
    case noSuchProject
    case noSuchDocument
    /// The same words were changed since the text was read. Read it again.
    case changedSince
    /// The file is locked, or a link to a place outside the vault.
    case notWritable
    /// Its companion makes the file private or leaves parts of it out for AIs,
    /// or it is in a folder that no AI may see. A copy is in another place and
    /// has no companion, so it would lose that.
    case leftOutForAI
}

/// The base vault's pads and the single place commands are applied.
public final class Workspace: @unchecked Sendable {
    public let vault: BaseVault
    private let lock = NSLock()
    private var stores: [Pad: NoteStore] = [:]
    private let planEdits: PlanEdits
    private var linkedVaults: [URL] = []
    /// Folders of linked vaults, which may lie inside this one. Nothing is
    /// ever created there.
    public var linkedFolders: [URL] {
        get { lock.withLock { linkedVaults } }
        set { lock.withLock { linkedVaults = newValue } }
    }
    /// For files in no pad, and for an AI's edits. Tests put another
    /// program's save beside it.
    var swap: @Sendable (URL, URL) -> Int32 = VaultFile.swap

    public init(vault: BaseVault) {
        self.vault = vault
        try? vault.ensure()
        planEdits = PlanEdits(vault)
        for name in projects { FileSave.takeUpDrafts(in: project(name).docs, of: vault) }
        CompanionMove.tidyTrash(of: vault)
    }

    public func store(for pad: Pad) -> NoteStore {
        lock.withLock {
            if let s = stores[pad] { return s }
            let s = makeStore(pad)
            stores[pad] = s
            return s
        }
    }

    public func provisionalEdit(of id: UUID) -> ProvisionalPlanEdit {
        ProvisionalPlanEdit(planEdits, id)
    }

    /// Includes failed saves after the person moved to another note or pad.
    public func unsavedPadNotes() -> [(pad: Pad, id: UUID)] {
        let loaded = lock.withLock { stores }
        return loaded.flatMap { pad, store in store.unsavedIDs.map { (pad, $0) } }
    }

    /// After the last editor switches vaults, history or the Void can keep
    /// this workspace alive. Only release cached pads once pending text has
    /// been saved or recovered and every affected plan has been paused.
    public func releaseClosedPads() {
        let closed = lock.withLock {
            let closed = Array(stores.values)
            stores.removeAll()
            return closed
        }
        // A background scan may retain a store beyond the switch. A late
        // flush must not replay the recovered typing into a repaired file.
        for store in closed {
            for id in store.unsavedIDs { _ = store.release(id: id) }
        }
    }

    /// Project names, from folders under `Projects/`, sorted.
    public var projects: [String] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: vault.projects, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public var pads: [Pad] { [.scratch, .clipboard] + projects.map(Pad.project) }

    public func projectFolder(_ name: String) -> URL {
        vault.projects.appendingPathComponent(name, isDirectory: true)
    }

    public func project(_ name: String) -> ProjectFiles {
        ProjectFiles(vault: vault, name: name)
    }

    /// Flushes every open pad's staged typing.
    public func flushAll() {
        for s in lock.withLock({ Array(stores.values) }) { s.flush() }
    }

    /// Checks the same pads as flushAll, including notes no longer on screen.
    public func hasUnsavedPadEdits(at file: URL) -> Bool {
        let identity = FileIdentity(of: file)
        return lock.withLock { Array(stores.values) }.contains { $0.hasUnsavedFile(file, identity: identity) }
    }

    /// `patience` is how long an `.agent`, `.turn` or `.handedLine` command waits
    /// while another process changes the same records. A button on the main thread passes a short one.
    @discardableResult
    public func apply(_ command: ContextCommand, patience: Duration = .seconds(5)) throws -> CommandResult {
        switch command {
        case .openDailyNote(let date, let zone):
            let day = NoteTemplate.expand("{{date}}", at: date, timeZone: zone)
            let url = vault.scratch.appendingPathComponent(day + ".md")
            if !FileManager.default.fileExists(atPath: url.path) {
                // Made by another program a moment ago is as good.
                do { try VaultFile.create(Data(("# " + day + "\n\n").utf8), at: url) } catch let error as POSIXError where error.code == .EEXIST {}
            }
            let s = store(for: .scratch)
            _ = s.reloadFromDisk()
            guard let note = s.liveNotes.first(where: { s.fileURL(id: $0.id)?.standardizedFileURL.path == url.standardizedFileURL.path }) else {
                throw WorkspaceError.noSuchNote
            }
            return .note(note.id)
        case .createFromTemplate(let template, let date, let zone):
            return .note(store(for: .scratch).create(text: NoteTemplate.expand(template, at: date, timeZone: zone)).id)
        case .createNote(let pad, let text):
            return .note(store(for: pad).create(text: text).id)
        case .renameNote(let pad, let id, let name):
            let s = try existing(pad, id)
            // As the store makes it. What isn't a name it refuses.
            let plain = name.trimmingCharacters(in: .whitespacesAndNewlines), stem = plain.hasSuffix(".md") ? String(plain.dropLast(3)) : plain
            let before = s.fileURL(id: id)
            defer { copiesFollow(before, to: s.fileURL(id: id)) }
            if let old = before, !stem.isEmpty, !stem.contains("/") {
                try taking(companionOf: old, to: s.folder.appendingPathComponent(stem + ".md")) { try s.rename(id: id, name: name) }
            } else { try s.rename(id: id, name: name) }
            return .note(id)
        case .setText(let pad, let id, let text):
            let s = try existing(pad, id)
            try s.update(id: id, text: text)
            return .note(id)
        case .stageText(let pad, let id, let text):
            let s = try existing(pad, id)
            s.stage(id: id, text: text)
            return .note(id)
        case .append(let pad, let id, let text):
            let s = try existing(pad, id)
            let base = s.note(id: id)?.text ?? ""
            try s.update(id: id, text: base.isEmpty ? text : base + "\n" + text, from: base)
            return .note(id)
        case .replace(let pad, let id, let range, let replacement):
            let s = try existing(pad, id)
            let base = (s.note(id: id)?.text ?? "") as NSString
            guard range.location != NSNotFound, NSMaxRange(range) <= base.length else { throw WorkspaceError.badRange }
            try s.update(id: id, text: base.replacingCharacters(in: range, with: replacement), from: base as String)
            return .note(id)
        case .trash(let pad, let id):
            trashNote(try existing(pad, id), id)
            return .none
        case .recoverTrashedNote(let pad, let id):
            guard try existing(pad, id).recoverTrashedNote(id: id) else { throw WorkspaceError.notWritable }
            return .none
        case .restore(let pad, let id):
            _ = try restoreNote(try existing(pad, id), id, now: nil)
            return .note(id)
        case .restoreMany(let pad, let ids, let now):
            let s = store(for: pad)
            var all = NoteStore.BulkRestoreResult(restored: 0, skippedExpired: 0)
            for id in ids {
                guard let one = try? restoreNote(s, id, now: now) else { continue }
                all.restored += one.restored
                all.skippedExpired += one.skippedExpired
            }
            return .restored(all)
        case .destroy(let pad, let id):
            destroyNote(try existing(pad, id), id)
            return .none
        case .createProject(let name):
            return .project(try createProject(name))
        case .captureClip(let text):
            let s = store(for: .clipboard)
            if s.liveNotes.first?.text == text { return .none }
            return .note(s.create(text: text).id)
        case .addDocument(let name, let file):
            let p = try existingProject(name)
            try FileManager.default.createDirectory(at: p.docs, withIntermediateDirectories: true)
            let stem = file.deletingPathExtension().lastPathComponent
            let ext = file.pathExtension.isEmpty ? "md" : file.pathExtension
            // Copied under a hidden name first: another program never sees half.
            let draft = p.docs.appendingPathComponent(".\(UUID().uuidString).context-copy")
            defer { try? FileManager.default.removeItem(at: draft) }
            try FileManager.default.copyItem(at: file, to: draft)
            if (try? draft.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                guard let hidden = try? vault.hiddenFromAIs(), !hidden.hides(at: file) || hidden.hides(at: p.docs) else { throw WorkspaceError.leftOutForAI }
                guard let hash = try? DocumentFile(reading: draft).hash, CompanionRule(vault: vault).verdict(for: file, hash: hash) == .whole
                else { throw WorkspaceError.leftOutForAI }
            }
            _ = try VaultFile.move(draft, stem: stem, ext: ext, to: p.docs)
            return .project(name)
        case .writeDocument(let name, let fileName, let text, let base):
            let p = try existingProject(name)
            let url = p.docs.appendingPathComponent(fileName)
            guard !fileName.contains("/"), !fileName.hasPrefix("."), FileManager.default.fileExists(atPath: url.path) else {
                throw WorkspaceError.noSuchDocument
            }
            do { try FileSave(vault: vault, url: url, swap: swap).save(text, base: base) } catch FileSave.Failure.missing {
                throw WorkspaceError.noSuchDocument
            } catch FileSave.Failure.locked {
                throw WorkspaceError.notWritable
            }
            return .project(name)
        case .renameDocument(let project, let fileName, let name):
            let p = try existingProject(project)
            guard !fileName.contains("/"), !fileName.hasPrefix("."),
                  !name.isEmpty, !name.contains("/"), !name.contains(":"),
                  !name.hasPrefix(".") else { throw WorkspaceError.noSuchDocument }
            let old = p.docs.appendingPathComponent(fileName)
            let destination = Self.renamed(old, name)
            if old == destination { return .document(project: project, fileName: fileName) }
            guard FileManager.default.fileExists(atPath: old.path),
                  !FileManager.default.fileExists(atPath: destination.path) else { throw WorkspaceError.noSuchDocument }
            try taking(companionOf: old, to: destination) { try VaultFile.move(old, to: destination) }
            copiesFollow(old, to: destination)
            return .document(project: project, fileName: destination.lastPathComponent)
        case .removeDocument(let name, let fileName):
            let p = try existingProject(name)
            let url = p.docs.appendingPathComponent(fileName)
            guard !fileName.contains("/"), FileManager.default.fileExists(atPath: url.path) else {
                throw WorkspaceError.noSuchDocument
            }
            let trash = vault.trash.appendingPathComponent("Projects/\(name)/docs", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let stem = url.deletingPathExtension().lastPathComponent
            let trashed = try VaultFile.move(url, stem: stem, ext: url.pathExtension, to: trash)
            trashCompanion(of: url, now: trashed)
            return .document(project: name, fileName: trashed.lastPathComponent)
        case .restoreDocument(let name, let trashed):
            let p = try existingProject(name)
            let file = vault.trash.appendingPathComponent("Projects/\(name)/docs/\(trashed)")
            guard !trashed.contains("/"), !trashed.hasPrefix("."), FileManager.default.fileExists(atPath: file.path) else {
                throw WorkspaceError.noSuchDocument
            }
            try FileManager.default.createDirectory(at: p.docs, withIntermediateDirectories: true)
            var back = trashed
            try bringingBack(file, to: p.docs) { place in
                let url = try VaultFile.move(file, stem: place.deletingPathExtension().lastPathComponent, ext: file.pathExtension, to: p.docs)
                back = url.lastPathComponent
                return url
            }
            return .document(project: name, fileName: back)
        case .companion(let command):
            return .companion(try applyCompanion(command))
        case .attachReference(let name, let reference):
            try updateManifest(name) { m in
                m.references.removeAll { $0.ref == reference.ref }
                m.references.append(reference)
            }
            return .project(name)
        case .detachReference(let name, let ref):
            try updateManifest(name) { $0.references.removeAll { $0.ref == ref } }
            return .project(name)
        case .setHarness(let name, let kind, let enabled):
            try updateManifest(name) { m in
                m.harnesses.removeAll { $0 == kind }
                if enabled { m.harnesses.append(kind) }
            }
            return .project(name)
        case .setRouterSync(let name, let enabled):
            try updateManifest(name) { $0.routerSync = enabled }
            return .project(name)
        case .agent(let command):
            return .agent(try applyAgent(command, patience: patience))
        case .turn(let command, let seen):
            return .turn(try applyTurn(command, seen: seen, patience: patience))
        case .property(let command):
            return try applyProperty(command)
        case .handedLine(let command):
            return .handedLine(try applyHandedLine(command, patience: patience))
        case .drop(let command):
            return try applyDrop(command)
        case .copy(let command):
            return try applyCopy(command)
        }
    }

    // MARK: - Private

    private func existingProject(_ name: String) throws -> ProjectFiles {
        let p = project(name)
        guard projects.contains(name) else { throw WorkspaceError.noSuchProject }
        return p
    }

    private func updateManifest(_ name: String, _ change: (inout ProjectManifest) -> Void) throws {
        let p = try existingProject(name)
        var m = p.manifest()
        change(&m)
        try p.save(m)
    }

    private func existing(_ pad: Pad, _ id: UUID) throws -> NoteStore {
        let s = store(for: pad)
        guard s.note(id: id) != nil else { throw WorkspaceError.noSuchNote }
        return s
    }

    private func createProject(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = NoteFileName.slug(trimmed)
        // slug() falls back to "Untitled" when nothing usable is left.
        guard !trimmed.isEmpty, name != "Untitled" || trimmed == "Untitled" else {
            throw WorkspaceError.badProjectName
        }
        let folder = projectFolder(name)
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder.appendingPathComponent("docs", isDirectory: true), withIntermediateDirectories: true)
            do { try VaultFile.create(Data("# \(name)\n\n".utf8), at: folder.appendingPathComponent("context.md")) } catch let error as POSIXError where error.code == .EEXIST {}
        }
        lock.withLock { stores[.project(name)] = nil }
        return name
    }

    private func makeStore(_ pad: Pad) -> NoteStore {
        switch pad {
        case .scratch:
            return NoteStore(vault: vault, folder: vault.scratch, trash: vault.trash, index: vault.index, edits: planEdits)
        case .clipboard:
            return NoteStore(
                vault: vault, folder: vault.clipboard,
                trash: vault.trash.appendingPathComponent("Clipboard", isDirectory: true),
                index: vault.state.appendingPathComponent("index-clipboard.json"),
                options: .init(expireAfter: ClipboardPolicy.lifetime), edits: planEdits
            )
        case .project(let name):
            return NoteStore(
                vault: vault, folder: projectFolder(name),
                trash: vault.trash.appendingPathComponent("Projects/\(name)", isDirectory: true),
                index: vault.state.appendingPathComponent("index-project-\(name).json"),
                options: .init(singleNoteStem: "context"), edits: planEdits
            )
        }
    }
}
