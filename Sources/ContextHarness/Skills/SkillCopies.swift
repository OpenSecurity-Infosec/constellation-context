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
    /// Matt said yes to the scripts of a skill brought in from outside.
    public var scriptsApproved: Bool

    public init(name: String, folder: URL, origin: Origin = .broughtIn, scriptsApproved: Bool = false) {
        self.name = name
        self.folder = folder
        self.origin = origin
        self.scriptsApproved = scriptsApproved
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
public final class SkillCopies: Sendable {
    public typealias Hides = @Sendable (_ file: URL, _ data: Data) -> Bool

    public let ledger: SkillCopyLedger
    public let targets: [any SkillTarget]
    private let hides: Hides
    private let limits: SkillSnapshot.Limits
    private let turn = NSLock()

    /// `hides` is the one privacy check: pass `HiddenFromAIs.hides(_:_:)` from the
    /// vault. The default only knows `#private`.
    public init(ledger: SkillCopyLedger, targets: [any SkillTarget],
                hides: @escaping Hides = { _, data in NotePrivacy.isPrivate(data: data) },
                limits: SkillSnapshot.Limits = SkillSnapshot.Limits()) {
        self.ledger = ledger
        self.targets = targets
        self.hides = hides
        self.limits = limits
    }

    // MARK: - Reading

    public func rows(for skill: SkillSource) -> [SkillCopyRow] {
        turn.lock(); defer { turn.unlock() }
        let here = try? SkillSnapshot.read(skill.folder, limits: limits)
        return targets.map { target in
            SkillCopyRow(target: target.id, displayName: target.displayName,
                         enabled: (try? ledger.isEnabled(target.id)) ?? false,
                         state: here.flatMap { state(skill.name, here: $0, target) })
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
        let (here, there, state) = try look(skill, target)
        switch state {
        case .same: try remember(skill, target, here); return .unchanged
        case .behind, .gone: return try put(skill, target, here, expecting: there?.fingerprint)
        case .editedThere, .bothEdited: throw SkillCopyError.wouldOverwrite(state)
        }
    }

    /// Matt chose this side over an edit made over there. Only with `confirmed`.
    public func replaceThere(_ skill: SkillSource, target id: String, confirmed: Bool) throws -> SkillCopyOutcome {
        guard confirmed else { throw SkillCopyError.wouldOverwrite(.editedThere) }
        turn.lock(); defer { turn.unlock() }
        let target = try find(id)
        let (here, there, _) = try look(skill, target)
        return try put(skill, target, here, expecting: there?.fingerprint)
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
            guard let folder = target.folder(for: record.skill) else { continue }
            guard let there = try? SkillSnapshot.read(folder, limits: limits) else {
                // Already gone: nothing to remove. Anything unreadable stays.
                if !FileManager.default.fileExists(atPath: folder.path), (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path)) == nil {
                    try ledger.forget(skill: record.skill, target: id)
                }
                continue
            }
            guard there.fingerprint == record.sentHash else { continue }
            do { try FileManager.default.removeItem(at: folder) } catch { continue }
            try ledger.forget(skill: record.skill, target: id)
            removed.append(record.skill)
        }
        return removed
    }

    // MARK: - Steps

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

    private func look(_ skill: SkillSource, _ target: any SkillTarget) throws -> (SkillSnapshot, SkillSnapshot?, CopyState) {
        guard let folder = target.folder(for: skill.name) else { throw SkillCopyError.badName }
        let here = try SkillSnapshot.read(skill.folder, limits: limits)
        let there: SkillSnapshot?
        do { there = try SkillSnapshot.read(folder, limits: limits) } catch SkillCopyError.missing { there = nil }
        catch { throw SkillCopyError.wouldOverwrite(.bothEdited) }
        let sent = try ledger.record(skill: skill.name, target: target.id)?.sentHash ?? ""
        return (here, there, copyState(here: here.fingerprint, sent: sent, there: there?.fingerprint))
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
        guard try ledger.record(skill: skill.name, target: target.id)?.sentHash != here.fingerprint else { return }
        try ledger.remember(skill: skill.name, target: target.id, sentHash: here.fingerprint)
    }

    /// Checks, then writes the copy next to its place and swaps it in.
    private func put(_ skill: SkillSource, _ target: any SkillTarget, _ here: SkillSnapshot, expecting: String?) throws -> SkillCopyOutcome {
        guard let destination = target.folder(for: skill.name) else { throw SkillCopyError.badName }
        guard here.files.contains(where: { $0.path == "SKILL.md" }) else { throw SkillCopyError.missing }
        // Anything private or hidden stops the whole skill: fail closed.
        for file in here.textFiles where hides(skill.folder.appendingPathComponent(file.path), file.data) {
            throw SkillCopyError.hiddenFromAIs
        }
        let scripts = here.scripts
        if skill.origin == .broughtIn, !scripts.isEmpty, !skill.scriptsApproved { throw SkillCopyError.scriptsNeedApproval(scripts) }

        let fm = FileManager.default
        let root = target.skillsRoot
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let temp = root.appendingPathComponent(".context-copy-" + UUID().uuidString, isDirectory: true)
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
        try ledger.remember(skill: skill.name, target: target.id, sentHash: here.fingerprint)
        return expecting == nil ? .copied : .updated
    }
}
