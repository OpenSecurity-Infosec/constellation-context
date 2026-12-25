import Foundation
import InkCore

/// Thrown by the injected save closure when the file on disk is no longer the
/// version the caller expected. The document then joins its board with the
/// newest file and saves the result; a changed file is never overwritten.
public struct WhiteboardSaveConflict: Error, Equatable, Sendable {
    public init() {}
}

/// Saving for one board, through closures the app connects to `Workspace`.
///
/// Saves half a second after the last change, one save at a time. The board is
/// clean only when the version that reached the disk is the one on screen, so
/// an edit during a save is saved next. A failed save is tried again with
/// growing pauses until it works; the document keeps itself alive for that.
@MainActor
public final class WhiteboardDocument {
    /// Writes the bytes if the file is still at `expectedVersion`, and answers
    /// with the new version.
    public typealias Save = (_ data: Data, _ expectedVersion: String) async throws -> String
    /// Reads the file: its bytes and the version `Save` would expect.
    public typealias Load = () async throws -> (data: Data, version: String)

    public enum State: Equatable, Sendable {
        case saved
        /// Changed, and to be saved in a moment.
        case unsaved
        case saving
        /// The last save failed. Another try comes by itself.
        case failed
    }

    /// The one sentence shown while a board cannot be saved.
    public static let saveFailureSentence = "This board could not be saved. It is still open here."

    public let editor: BoardEditor
    public private(set) var expectedVersion: String
    public private(set) var state = State.saved { didSet { if state != oldValue { onStateChange?(state) } } }
    public var onStateChange: ((State) -> Void)?
    /// The board now holds what somebody else saved; show it.
    public var onJoin: ((EditOutcome) -> Void)?

    public var isDirty: Bool { editor.revision != savedRevision }

    private let save: Save
    private let load: Load
    private let delay: Duration
    private let pauses: [Duration]
    private var savedRevision: Int
    private var seenRevision: Int
    private var failures = 0
    private var timer: Task<Void, Never>?
    private var running: Task<Bool, Never>?

    public init(
        editor: BoardEditor, expectedVersion: String, save: @escaping Save, load: @escaping Load,
        delay: Duration = .milliseconds(500),
        pauses: [Duration] = [2, 4, 8, 16, 32, 60].map { .seconds($0) }
    ) {
        self.editor = editor
        self.expectedVersion = expectedVersion
        self.save = save
        self.load = load
        self.delay = delay
        self.pauses = pauses
        savedRevision = editor.revision
        seenRevision = editor.revision
    }

    public static func open(load: @escaping Load, save: @escaping Save) async throws -> WhiteboardDocument {
        let file = try await load()
        return WhiteboardDocument(editor: BoardEditor(file: try BoardFile(file.data)), expectedVersion: file.version, save: save, load: load)
    }

    /// Call after every edit. Saves half a second after the last one.
    public func markChanged() {
        guard isDirty, editor.revision != seenRevision else { return }
        seenRevision = editor.revision
        if state == .saved { state = .unsaved }
        // A running save, or the pause after a failed one, looks again itself.
        if running == nil, failures == 0 { wait(delay) }
    }

    private func wait(_ time: Duration) {
        timer?.cancel()
        timer = Task {
            guard (try? await Task.sleep(for: time)) != nil else { return }
            // From here on nothing may cancel the save.
            timer = nil
            _ = await saveOnce()
        }
    }

    /// Saves everything there is now. False when it could not; the board is
    /// kept, and is tried again.
    @discardableResult
    public func saveNow() async -> Bool {
        while isDirty {
            // One that is running may have begun before the last edit.
            let hadBegun = running != nil
            if await !saveOnce(), !hadBegun { return false }
        }
        return true
    }

    /// Ends a drag as if the mouse were let go, and waits for the last save.
    /// False when the board is not on disk. Then keep it: nothing is dropped,
    /// and it is still being tried again.
    public func close() async -> Bool {
        editor.finishGesture()
        return await saveNow()
    }

    private func saveOnce() async -> Bool {
        if let running { return await running.value }
        timer?.cancel()
        timer = nil
        guard isDirty else { return true }
        state = .saving
        let task = Task {
            let worked = await write()
            running = nil
            failures = worked ? 0 : failures + 1
            if !worked {
                state = .failed
                wait(pauses[min(failures, pauses.count) - 1])
            } else if isDirty {
                state = .unsaved
                wait(delay)
            } else {
                state = .saved
            }
            return worked
        }
        running = task
        return await task.value
    }

    private func write() async -> Bool {
        do {
            // A busy file may change again between reading and writing it.
            for _ in 0..<5 {
                let revision = editor.revision
                let data = try await Self.encoded(editor.file)
                do {
                    expectedVersion = try await save(data, expectedVersion)
                    savedRevision = revision
                    return true
                } catch is WhiteboardSaveConflict {
                    let newest = try await load()
                    let outcome = try editor.applyRemote(data: newest.data)
                    expectedVersion = newest.version
                    onJoin?(outcome)
                }
            }
        } catch {}
        return false
    }

    /// Away from the main thread: a large board takes a while.
    private nonisolated static func encoded(_ file: BoardFile) async throws -> Data {
        try await Task.detached(priority: .userInitiated) { try file.encoded() }.value
    }
}
