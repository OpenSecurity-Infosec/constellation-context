import ContextDomain
import ContextHarness
import ContextStore
import ContextVault
import Foundation

/// "Projects with linked notes": a project's context file is made again when a
/// note of the base vault changes, but nothing says so when one in Anytype or
/// another vault does. This job reads those notes and makes the file again.
struct LinkedNotesJob: RefreshJob {
    let id = "linkedNotes"
    let title = "Projects with linked notes"
    let about = "Reads linked notes and updates the projects\u{2019} context files"
    let usesModel = false
    let times: [RefreshWhen] = [.every(minutes: 15), .every(minutes: 60), .daily(hour: 7, weekdaysOnly: false), .daily(hour: 7, weekdaysOnly: true)]

    /// How soon to look again for a vault that didn't answer.
    static let unreachable: TimeInterval = 30 * 60

    var projects: @MainActor @Sendable () -> [ProjectFiles]
    var connectors: @MainActor @Sendable () async -> [String: any VaultConnector]
    /// Makes the file. True when it is another one now, and throws when it
    /// could not be written.
    var write: @MainActor @Sendable (ProjectFiles, [String: any VaultConnector]) async throws -> Bool

    private struct Kept: Sendable {
        var projects: [ProjectFiles]
        var connectors: [String: any VaultConnector]
        var isWhole: Bool
    }

    private func linked() async -> [ProjectFiles] {
        let all = await projects()
        return await Task.detached(priority: .utility) { all.filter { !$0.manifest().references.isEmpty } }.value
    }

    func isThere() async -> Bool { await !linked().isEmpty }

    func read(_ question: RefreshQuestion) async throws -> RefreshReading {
        let connectors = await connectors()
        var inputs: [RefreshInput] = [], reached: [ProjectFiles] = [], isWhole = true
        for project in await linked() {
            var own: [RefreshInput] = [], isReached = true
            for reference in project.manifest().references {
                let id = [project.name, reference.ref.vaultID, reference.ref.noteID].joined(separator: "\n")
                guard let connector = connectors[reference.ref.vaultID] else {
                    own.append(RefreshInput(id: id, hash: "not linked"))
                    continue
                }
                do {
                    own.append(RefreshInput(id: id, hash: RefreshInput.hash(Data(try await connector.read(reference.ref).document.text.utf8))))
                } catch VaultError.notFound {
                    own.append(RefreshInput(id: id, hash: "gone"))
                } catch {
                    // The app is closed, for one. The file stays as it is, with the note in it.
                    isReached = false
                }
            }
            if isReached { (inputs, reached) = (inputs + own, reached + [project]) } else { isWhole = false }
        }
        guard isWhole || !reached.isEmpty else { throw RefreshStop.waits(until: question.now.addingTimeInterval(Self.unreachable), .unreachable) }
        return RefreshReading(inputs, reason: isWhole ? nil : .unreachable, kept: Kept(projects: reached, connectors: connectors, isWhole: isWhole))
    }

    func run(_ reading: RefreshReading, _ spent: RefreshSpent) async throws -> RefreshDone {
        guard let kept = reading.kept as? Kept else { return RefreshDone(changes: 0) }
        var done = RefreshDone(changes: 0, reason: kept.isWhole ? nil : .unreachable)
        var failed = false
        for project in kept.projects {
            do { if try await write(project, kept.connectors) { done.changes += 1 } } catch { failed = true }
        }
        // Not taken for read: an old note, or one that is private now, may still be in the file.
        if failed { throw RefreshStop.failed(.failed) }
        return done
    }
}
