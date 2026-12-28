import ContextVault
import Foundation

/// A skill in Context, as the copies need to see it.
public struct SkillSource: Sendable {
    public enum Origin: Sendable { case madeHere, broughtIn }

    public var name: String
    /// The skill's folder: `SKILL.md` and what comes with it.
    public var folder: URL
    /// Fail closed: a skill is treated as brought in unless the caller says it was made here.
    public var origin: Origin
    /// `SkillSnapshot.scriptsFingerprint` of the scripts Matt said yes to, for a
    /// skill brought in from outside. A script that changes since is not approved.
    public var approvedScripts: String?

    public init(name: String, folder: URL, origin: Origin = .broughtIn, approvedScripts: String? = nil) {
        self.name = name
        self.folder = folder
        self.origin = origin
        self.approvedScripts = approvedScripts
    }
}

/// One line of "Where it goes".
public struct SkillCopyRow: Equatable, Sendable {
    public var target: String
    public var displayName: String
    /// The app's switch. The state is shown whether or not it is on.
    public var enabled: Bool
    /// Nil only when Context could not read the skill here (then nothing is changed).
    public var state: CopyState?

    /// "same as here", "one edit behind", "not there", "edited over there", "edited in both".
    public var words: String {
        switch state {
        case .same: "same as here"
        case .behind: "one edit behind"
        case .gone: "not there"
        case .editedThere: "edited over there"
        case .bothEdited: "edited in both"
        case nil: "can't read"
        }
    }

    /// Whether the screen offers `Update`.
    public var canUpdate: Bool { enabled && state == .behind }
}

public enum SkillCopyOutcome: Equatable, Sendable {
    case copied, updated, unchanged
    /// An edit over there is kept as it is.
    case kept(CopyState)
    /// A copy that was taken away is not put back by itself.
    case leftRemoved
    case refused(SkillCopyError)
    case off
}

/// Puts copies of skills into other apps, and only ever those. One at a time.
///
/// The lock is in this process only. An edit made in the other app between the
/// last look and the swap, or a second Context process, can still be lost; the
/// gap is small. Calls are synchronous and read files: the screen should call
/// them off the main actor.
public final class SkillCopies: Sendable {
    /// Whether a file is kept from AIs. `data` is nil for one that can't be
    /// read as text, such as a PDF or a Word file: then the place decides.
    public typealias Hides = @Sendable (_ file: URL, _ data: Data?) -> Bool

    public let ledger: SkillCopyLedger
    public let targets: [any SkillTarget]
    private let hides: Hides
    private let limits: SkillSnapshot.Limits
    private let turn = NSLock()
    private let workRoot: URL?
    /// Whose skills these are. The list of copies is one for all vaults.
    private let vault: String?

    /// `hides` is the one privacy check: pass `HiddenFromAIs.hides(_:_:)` from the
    /// vault, and `hides(at:)` for a file without text. The default only knows
    /// `#private`.
    public init(ledger: SkillCopyLedger, targets: [any SkillTarget],
                hides: @escaping Hides = { _, data in data.map { NotePrivacy.isPrivate(data: $0) } ?? false },
                limits: SkillSnapshot.Limits = SkillSnapshot.Limits(),
                workRoot: URL? = nil, vault: String? = nil) {
        self.vault = vault
        self.workRoot = workRoot
        self.ledger = ledger
        self.targets = targets
        self.hides = hides
        self.limits = limits
    }

    // MARK: - Reading

    /// Changes nothing in any app. This vault's copy that is the same again,
    /// because somebody made one edit on both sides, is learned as it is now:
    /// it can be taken away then, and the next edit here is one edit.
    public func rows(for skill: SkillSource) -> [SkillCopyRow] {
        turn.lock(); defer { turn.unlock() }
        let here = try? SkillSnapshot.read(skill.folder, limits: limits)
        return targets.map { target in
            let state = here.flatMap { self.state(skill.name, here: $0, target) }
            if state == .same, let here { try? remember(skill, target, here) }
            return SkillCopyRow(target: target.id, displayName: target.displayName,
                                enabled: (try? ledger.isEnabled(target.id)) ?? false, state: state)
        }
    }

    /// Paths that differ between here and one app, for "Show me".
    public func differences(for skill: SkillSource, target id: String) throws -> [String] {
        turn.lock(); defer { turn.unlock() }
        let target = try find(id)
        let here = try SkillSnapshot.read(skill.folder, limits: limits)
        guard let folder = target.folder(for: skill.name), let there = try? SkillSnapshot.read(folder, limits: limits) else {
            return here.files.map(\.path)
        }
        return here.differences(from: there)
    }

    // MARK: - Writing

    /// Puts a skill into every app that is on: new copies where there is none
    /// (and none was taken away), and updates where only this side changed.
    public func sync(_ skill: SkillSource) -> [String: SkillCopyOutcome] {
        turn.lock(); defer { turn.unlock() }
        var results: [String: SkillCopyOutcome] = [:]
        for target in targets {
            guard (try? ledger.isEnabled(target.id)) == true else { results[target.id] = .off; continue }
            results[target.id] = guarded { try syncOne(skill, target) }
        }
        return results
    }

    /// The `Update` button: only for a copy that is behind, or one that is not there.
    public func update(_ skill: SkillSource, target id: String) throws -> SkillCopyOutcome {
        turn.lock(); defer { turn.unlock() }
        let target = try find(id)
        guard (try? ledger.isEnabled(id)) == true else { throw SkillCopyError.targetOff(id) }
        let (here, there, state) = try look(skill, target)
        switch state {
        case .same:
            // Asked for here, so from now on it is this vault's.
            if let record = try ledger.record(skill: skill.name, target: id), record.vault != vault || record.sentHash != here.fingerprint {
                try ledger.remember(skill: skill.name, target: id, sentHash: here.fingerprint, vault: vault)
            }
            return .unchanged
        case .behind, .gone: return try put(skill, target, here, expecting: there?.fingerprint)
        case .editedThere, .bothEdited: throw SkillCopyError.wouldOverwrite(state)
        }
    }

    /// Matt chose this side over an edit made over there. Only with `confirmed`.
    public func replaceThere(_ skill: SkillSource, target id: String, confirmed: Bool) throws -> SkillCopyOutcome {
        guard confirmed else { throw SkillCopyError.wouldOverwrite(.editedThere) }
        turn.lock(); defer { turn.unlock() }
        let target = try find(id)
        guard (try? ledger.isEnabled(id)) == true else { throw SkillCopyError.targetOff(id) }
        let (here, there, state) = try look(skill, target)
        // A copy too big to read whole can't be kept aside or checked.
        guard there != nil || state == .gone else { throw SkillCopyError.wouldOverwrite(state) }
        // Keep the edited copy first, outside the app's skills folder.
        if there != nil, let folder = target.folder(for: skill.name) {
            let fm = FileManager.default
            let backup = backupFolder(target, skill.name).appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))", isDirectory: true)
            do {
                try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: folder, to: backup)
            } catch { throw SkillCopyError.writeFailed }
        }
        return try put(skill, target, here, expecting: there?.fingerprint)
    }

    /// Edited copies kept by `replaceThere`, oldest first.
    public func backups(for skill: String, target id: String) throws -> [URL] {
        let target = try find(id)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: backupFolder(target, skill).path)) ?? []
        return names.sorted().map { backupFolder(target, skill).appendingPathComponent($0, isDirectory: true) }
    }

    /// Switches an app. Turning it off takes away only copies Context put there
    /// that nobody has edited. Anything edited stays, and so does its record.
    @discardableResult
    public func setEnabled(_ id: String, _ enabled: Bool) throws -> [String] {
        turn.lock(); defer { turn.unlock() }
        let target = try find(id)
        try ledger.setEnabled(id, enabled)
        guard !enabled else { return [] }
        var removed: [String] = []
        for record in try ledger.records(target: id) {
            if try takeAway(record, from: target) { removed.append(record.skill) }
        }
        return removed
    }

    /// Takes one skill's copy out of one app, and leaves the app's switch and
    /// the other skills as they are. By the same rule: only a copy Context put
    /// there that nobody has edited goes. False when it stays.
    public func remove(_ skill: String, target id: String) throws -> Bool {
        turn.lock(); defer { turn.unlock() }
        let target = try find(id)
        guard let record = try ledger.record(skill: skill, target: id) else { return false }
        return try takeAway(record, from: target)
    }

    /// True when the copy was there, was Context's own, and is gone now.
    private func takeAway(_ record: SkillCopyLedger.Record, from target: any SkillTarget) throws -> Bool {
        guard let folder = target.folder(for: record.skill) else { return false }
        guard let there = try? SkillSnapshot.read(folder, limits: limits) else {
            // Already gone: nothing to remove. Anything unreadable stays.
            if !FileManager.default.fileExists(atPath: folder.path), (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path)) == nil {
                try ledger.forget(skill: record.skill, target: target.id)
            }
            return false
        }
        guard there.fingerprint == record.sentHash else { return false }
        do { try FileManager.default.removeItem(at: folder) } catch { return false }
        try ledger.forget(skill: record.skill, target: target.id)
        return true
    }

    // MARK: - Steps

    private func base(_ target: any SkillTarget) -> URL {
        workRoot ?? target.skillsRoot.deletingLastPathComponent().appendingPathComponent(".context-skill-work", isDirectory: true)
    }

    private func backupFolder(_ target: any SkillTarget, _ skill: String) -> URL {
        base(target).appendingPathComponent("backups", isDirectory: true).appendingPathComponent(target.id, isDirectory: true)
            .appendingPathComponent(skill, isDirectory: true)
    }

    private func find(_ id: String) throws -> any SkillTarget {
        guard let target = targets.first(where: { $0.id == id }) else { throw SkillCopyError.unknownTarget(id) }
        return target
    }

    private func guarded(_ body: () throws -> SkillCopyOutcome) -> SkillCopyOutcome {
        do { return try body() } catch let error as SkillCopyError { return .refused(error) } catch { return .refused(.writeFailed) }
    }

    private func state(_ name: String, here: SkillSnapshot, _ target: any SkillTarget) -> CopyState? {
        guard let folder = target.folder(for: name) else { return nil }
        let sent = (try? ledger.record(skill: name, target: target.id))?.sentHash ?? ""
        return copyState(here: here.fingerprint, sent: sent, there: thereFingerprint(folder))
    }

    /// Nil when there is no copy. A copy that cannot be read counts as edited:
    /// its fingerprint matches nothing, so it is never overwritten.
    private func thereFingerprint(_ folder: URL) -> String? {
        do { return try SkillSnapshot.read(folder, limits: limits).fingerprint } catch SkillCopyError.missing {
            return nil
        } catch { return "unreadable-" + UUID().uuidString }
    }

    /// The copy over there is nil when there is none (`.gone`), and when it has
    /// grown past the limits: that is somebody's edit, as `state` says too.
    private func look(_ skill: SkillSource, _ target: any SkillTarget) throws -> (SkillSnapshot, SkillSnapshot?, CopyState) {
        guard let folder = target.folder(for: skill.name) else { throw SkillCopyError.badName }
        let here = try SkillSnapshot.read(skill.folder, limits: limits)
        let there: SkillSnapshot?
        var found: String?
        do {
            there = try SkillSnapshot.read(folder, limits: limits)
            found = there?.fingerprint
        } catch SkillCopyError.missing { there = nil } catch SkillCopyError.tooBig {
            (there, found) = (nil, "too-big")
        } catch { throw SkillCopyError.wouldOverwrite(.bothEdited) }
        let sent = try ledger.record(skill: skill.name, target: target.id)?.sentHash ?? ""
        return (here, there, copyState(here: here.fingerprint, sent: sent, there: found))
    }

    private func syncOne(_ skill: SkillSource, _ target: any SkillTarget) throws -> SkillCopyOutcome {
        let (here, there, state) = try look(skill, target)
        switch state {
        case .same:
            // Learn the match, so a later edit over there is told from a stale copy.
            try remember(skill, target, here)
            return .unchanged
        case .behind: return try put(skill, target, here, expecting: there?.fingerprint)
        case .gone:
            if try ledger.record(skill: skill.name, target: target.id) != nil { return .leftRemoved }
            return try put(skill, target, here, expecting: nil)
        case .editedThere, .bothEdited: return .kept(state)
        }
    }

    private func remember(_ skill: SkillSource, _ target: any SkillTarget, _ here: SkillSnapshot) throws {
        // Only a copy Context wrote is learned. One it did not write stays unrecorded,
        // so turning the app off never removes it.
        // One of another vault isn't learned either: that vault would take an
        // edit made over there for its own old copy, and write over it.
        guard let record = try ledger.record(skill: skill.name, target: target.id), record.vault == vault, record.sentHash != here.fingerprint else { return }
        try ledger.remember(skill: skill.name, target: target.id, sentHash: here.fingerprint, vault: vault)
    }

    /// Checks, then writes the copy next to its place and swaps it in.
    private func put(_ skill: SkillSource, _ target: any SkillTarget, _ here: SkillSnapshot, expecting: String?) throws -> SkillCopyOutcome {
        guard let destination = target.folder(for: skill.name) else { throw SkillCopyError.badName }
        guard here.files.contains(where: { $0.path == "SKILL.md" }) else { throw SkillCopyError.missing }
        // Anything private or hidden stops the whole skill: fail closed.
        // Every file is asked about, also one without text to look in.
        let text = Set(try here.checkable().map(\.path))
        for file in here.files where hides(skill.folder.appendingPathComponent(file.path), text.contains(file.path) ? file.data : nil) {
            throw SkillCopyError.hiddenFromAIs
        }
        let scripts = here.scripts
        if skill.origin == .broughtIn, !scripts.isEmpty, skill.approvedScripts != here.scriptsFingerprint { throw SkillCopyError.scriptsNeedApproval(scripts) }

        let fm = FileManager.default
        let root = target.skillsRoot
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        // Written outside the skills folder (same volume), so the app never sees half a copy.
        let tempRoot = base(target).appendingPathComponent("tmp", isDirectory: true)
        try? fm.removeItem(at: tempRoot) // left by a crash; this process holds the only turn
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        let temp = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: temp, withIntermediateDirectories: false)
            for file in here.files {
                let url = temp.appendingPathComponent(file.path)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.data.write(to: url)
                try fm.setAttributes([.posixPermissions: file.executable ? 0o755 : 0o644], ofItemAtPath: url.path)
            }
            // Written bytes must be the bytes fingerprinted.
            guard try SkillSnapshot.read(temp, limits: limits).fingerprint == here.fingerprint else { throw SkillCopyError.writeFailed }
            // Look again at the last moment: an edit made meanwhile is kept.
            if thereFingerprint(destination) != expecting { throw SkillCopyError.changedMeanwhile }
            if expecting != nil {
                _ = try fm.replaceItemAt(destination, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: destination)
            }
        } catch {
            try? fm.removeItem(at: temp)
            throw (error as? SkillCopyError) ?? SkillCopyError.writeFailed
        }
        try ledger.remember(skill: skill.name, target: target.id, sentHash: here.fingerprint, vault: vault)
        return expecting == nil ? .copied : .updated
    }
}
