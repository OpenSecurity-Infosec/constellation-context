import ContextVault
import Darwin
import Foundation
import OSLog

/// A plan reader in another process must wait for the editor's next save.
/// Use a byte-range lock on the vault directory, which survives atomic note
/// saves, renames and index rewrites. No file or note text to sync or clean up.
/// Each workspace has its own open description. Shared locks let several
/// editors type; the last clean workspace (or process exit) clears the signal.
final class PlanEdits {
    private let root: String
    private var descriptor: Int32
    private let lock = NSLock()
    private var counts: [off_t: Int] = [:]

    init(_ vault: BaseVault) {
        root = vault.root.path
        descriptor = Self.openRoot(root)
    }

    private static func openRoot(_ path: String) -> Int32 {
        open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    }

    deinit { if descriptor >= 0 { close(descriptor) } }

    /// Reference count the slots so a collision only delays another plan.
    private func range(_ id: UUID, _ type: Int32) -> flock {
        let offset = withUnsafeBytes(of: id.uuid) { $0.prefix(8).reduce(Int64(0)) { ($0 << 8) | Int64($1) } }
        return flock(l_start: offset & (Int64.max >> 1), l_len: 1, l_pid: 0, l_type: Int16(type), l_whence: Int16(SEEK_SET))
    }

    /// Only on dirty transitions. Never wait for a reader or write to disk.
    func setPending(_ pending: Bool, for id: UUID) {
        var slot = range(id, pending ? F_RDLCK : F_UNLCK)
        lock.withLock {
            let offset = slot.l_start, before = counts[offset] ?? 0
            let after = before + (pending ? 1 : -1)
            counts[offset] = after > 0 ? after : nil
            guard (before == 0) != (after == 0) else { return }
            if descriptor < 0 {
                descriptor = Self.openRoot(root)
                if descriptor < 0 {
                    Logger().error("Could not signal a pending plan edit")
                    return
                }
                if !counts.isEmpty { pauseVault() }
                return
            }
            while fcntl(descriptor, F_OFD_SETLK, &slot) != 0 {
                if errno == EINTR { continue }
                // If a range cannot be reserved, pause the whole vault for
                // this workspace's lifetime. The reader tests for either lock.
                if pending { pauseVault() }
                break
            }
        }
    }

    private func pauseVault() {
        if flock(descriptor, LOCK_SH | LOCK_NB) != 0 { Logger().error("Could not pause plan reads") }
    }

    /// Query only. Taking an exclusive lock would get in the way of typing.
    func isClear(_ id: UUID) -> Bool {
        var lock = range(id, F_WRLCK)
        return fcntl(descriptor, F_OFD_GETLK, &lock) == 0 && lock.l_type == Int16(F_UNLCK)
    }
}

/// A text view can be ahead even of staged typing during a drag or IME edit.
/// Release only after staging the edit, or when the view discards it.
public final class ProvisionalPlanEdit {
    private let edits: PlanEdits
    private let id: UUID

    init(_ edits: PlanEdits, _ id: UUID) {
        self.edits = edits
        self.id = id
        edits.setPending(true, for: id)
    }

    deinit { edits.setPending(false, for: id) }
}
