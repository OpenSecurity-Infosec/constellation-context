import ContextDomain
import ContextHarness
import ContextStore
import Foundation

/// "Skills in other apps": brings the copies Context made up to date when the
/// skill here changes. It makes no new copy, leaves one that was edited over
/// there, taken away or made from another vault, and never sends a script the
/// person has not said yes to.
struct SkillCopyJob: RefreshJob {
    let id = "skills"
    let title = "Skills in other apps"
    let about = "Reads your skills and updates the copies Context made"
    let detail: String? = nil
    let usesModel = false
    let times: [RefreshWhen] = [.whenChanged, .every(minutes: 60), .daily(hour: 7, weekdaysOnly: false)]

    var shelf: @MainActor @Sendable () -> SkillShelf?

    func isThere() async -> Bool { await shelf()?.hasOwnCopies() == true }
    func hears(_ path: String) -> Bool { path.isEmpty || path == "Skills" || path.hasPrefix("Skills/") }

    func read(_ question: RefreshQuestion) async throws -> RefreshReading {
        guard let shelf = await shelf() else { return RefreshReading([]) }
        let copies = try await shelf.ownCopies()
        return RefreshReading(
            copies.map { RefreshInput(id: "\($0.app)/\($0.skill)", hash: $0.mark) }, reason: copies.contains(where: \.waitsForYes) ? .scripts : nil,
            // Behind although the skill here is as it was: an edit over there was taken back.
            hasWork: copies.contains(where: \.canBringUp), kept: copies)
    }

    func run(_ reading: RefreshReading, _ spent: RefreshSpent) async throws -> RefreshDone {
        guard let shelf = await shelf(), let copies = reading.kept as? [SkillShelf.OwnCopy] else { return RefreshDone(changes: 0) }
        var done = RefreshDone(changes: 0), failed = false
        for copy in copies where copy.state == .behind {
            do {
                if try await shelf.bringUp(copy) { done.changes += 1 }
            } catch SkillCopyError.scriptsNeedApproval { done.reason = .scripts } catch SkillCopyError.writeFailed, SkillCopyError.changedMeanwhile { failed = true } catch {
                // Hidden from AIs now, or edited over there: it stays as it is.
            }
        }
        if failed { throw RefreshStop.failed(.failed) }
        return done
    }
}
