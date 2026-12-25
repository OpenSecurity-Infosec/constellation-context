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
        /// The file cannot take this board, and trying again will not help. The
        /// way out is `saveCopy()`, or `closeWithoutSaving()`. Only an edit or
        /// `close()` tries the file once more.
        case stuck
    }

    /// Where a board is saved.
    public struct Place {
        var version: String
        var save: Save
        var load: Load

        public init(version: String, save: @escaping Save, load: @escaping Load) {
            self.version = version
            self.save = save
            self.load = load
        }
    }
    /// Writes a new file beside the board and answers where it is. It must never
    /// write over a file that is there.
    public typealias SaveCopy = (_ data: Data) async throws -> Place

    /// The one sentence shown while a board cannot be saved.
    public static let saveFailureSentence = "This board could not be saved. It is still open here."
    public static let stuckSentence = "This board is not saved, because its file cannot be joined with it, but you can save a copy."

    public let editor: BoardEditor
    public private(set) var expectedVersion: String
    public private(set) var state = State.saved { didSet { if state != oldValue { onStateChange?(state) } } }
    public var onStateChange: ((State) -> Void)?
    /// The board now holds what somebody else saved; show it.
    public var onJoin: ((EditOutcome) -> Void)?

    public var isDirty: Bool { editor.revision != savedRevision }

    private var save: Save
    private var load: Load
    private let copy: SaveCopy
    private let delay: Duration
    private let pauses: [Duration]
    private var savedRevision: Int
    private var seenRevision: Int
    private var failures = 0
    /// Failures in a row that lie in the board or its file, not in the disk.
    private var mismatches = 0
    private var timer: Task<Void, Never>?
    private var running: Task<Bool, Never>?

    public init(
        editor: BoardEditor, expectedVersion: String, save: @escaping Save, load: @escaping Load,
        saveCopy: @escaping SaveCopy, delay: Duration = .milliseconds(500),
        pauses: [Duration] = [2, 4, 8, 16, 32, 60].map { .seconds($0) }
    ) {
        self.editor = editor
        self.expectedVersion = expectedVersion
        self.save = save
        self.load = load
        copy = saveCopy
        self.delay = delay
        self.pauses = pauses
        savedRevision = editor.revision
        seenRevision = editor.revision
    }

    public static func open(load: @escaping Load, save: @escaping Save, saveCopy: @escaping SaveCopy) async throws -> WhiteboardDocument {
        let file = try await load()
        return WhiteboardDocument(editor: BoardEditor(file: try BoardFile(file.data)), expectedVersion: file.version,
                                  save: save, load: load, saveCopy: saveCopy)
    }

    /// Call after every edit. Saves half a second after the last one.
    public func markChanged() {
        guard isDirty, editor.revision != seenRevision else { return }
        seenRevision = editor.revision
        if state == .saved || state == .stuck { state = .unsaved }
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
    /// False when the board is not on disk. Then keep it: nothing is dropped.
    /// It is still being tried again, or when `state` is `stuck`, ask the user:
    /// `saveCopy()` or `closeWithoutSaving()`.
    public func close() async -> Bool {
        editor.finishGesture()
        return await saveNow()
    }

    /// Saves the board as a new file beside the old one, which stays as it is,
    /// and goes on with the new file. False when that did not work either.
    @discardableResult
    public func saveCopy() async -> Bool {
        editor.finishGesture()
        while let running { _ = await running.value }
        return await run { [self] in
            let revision = editor.revision
            guard let data = try? await Self.encoded(editor.file), let place = try? await copy(data) else { return .stuck }
            (expectedVersion, save, load) = (place.version, place.save, place.load)
            savedRevision = revision
            return .saved
        }
    }

    /// Stops trying. Only when the user said that their changes may go.
    public func closeWithoutSaving() async {
        while let running { _ = await running.value }
        timer?.cancel()
        timer = nil
    }

    private func saveOnce() async -> Bool {
        if let running { return await running.value }
        timer?.cancel()
        timer = nil
        guard isDirty else { return true }
        return await run(write)
    }

    private enum Result { case saved, failed, mismatch, stuck }

    /// Runs one save. There is never a second one beside it.
    private func run(_ save: @escaping () async -> Result) async -> Bool {
        timer?.cancel()
        timer = nil
        state = .saving
        let task = Task {
            let result = await save()
            running = nil
            // A file that is only half there may be whole in a moment.
            mismatches = result == .mismatch ? mismatches + 1 : 0
            failures = result == .failed || result == .mismatch ? failures + 1 : 0
            if result == .stuck || mismatches >= 3 {
                (failures, mismatches) = (0, 2)
                state = .stuck
            } else if failures > 0 {
                state = .failed
                wait(pauses[min(failures, pauses.count) - 1])
            } else if isDirty {
                state = .unsaved
                wait(delay)
            } else {
                state = .saved
            }
            return result == .saved
        }
        running = task
        return await task.value
    }

    private func write() async -> Result {
        // A busy file may change again between reading and writing it.
        for _ in 0..<5 {
            let revision = editor.revision
            guard let data = try? await Self.encoded(editor.file) else { return .mismatch }
            do {
                expectedVersion = try await save(data, expectedVersion)
                savedRevision = revision
                return .saved
            } catch is WhiteboardSaveConflict {
                guard let newest = try? await load() else { return .failed }
                guard let outcome = try? editor.applyRemote(data: newest.data) else { return .mismatch }
                expectedVersion = newest.version
                onJoin?(outcome)
            } catch {
                return .failed
            }
        }
        return .failed
    }

    /// Away from the main thread: a large board takes a while.
    private nonisolated static func encoded(_ file: BoardFile) async throws -> Data {
        try await Task.detached(priority: .userInitiated) { try file.encoded() }.value
    }
}
