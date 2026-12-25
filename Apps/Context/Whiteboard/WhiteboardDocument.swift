import Foundation
import InkCore

/// Thrown by the injected save closure when the file on disk is no longer
/// the version the caller expected. The document then loads the disk copy,
/// joins both boards with `BoardFile.merge` (through the editor) and saves
/// the result. A save never overwrites a changed file blindly.
public struct WhiteboardSaveConflict: Error, Equatable, Sendable {
    public init() {}
}

/// Saving for one board. The document opens data the pilot read through
/// the vault, and writes through an injected
/// `save(Data, expectedVersion)` closure that the pilot connects to
/// `Workspace`. Saves happen half a second after the last change and on
/// close. A failed save keeps the board in memory and says so in one
/// sentence; nothing is lost from the screen.
@MainActor
public final class WhiteboardDocument {
    public typealias Save = (Data, String) async throws -> String
    public typealias Load = () async throws -> Data

    /// The one sentence shown when a save fails.
    public static let saveFailureSentence =
        "This board could not be saved. It is still open here."

    public let editor: BoardEditor
    public private(set) var expectedVersion: String
    public private(set) var isDirty = false
    public private(set) var saveErrorMessage: String?
    /// Told about save errors so the frame can show the sentence.
    public var onSaveError: ((String?) -> Void)?

    private let save: Save
    private let load: Load?
    private let debounce: Duration
    private var pending: Task<Void, Never>?

    public init(
        editor: BoardEditor,
        expectedVersion: String,
        save: @escaping Save,
        load: Load? = nil,
        debounce: Duration = .milliseconds(500)
    ) {
        self.editor = editor
        self.expectedVersion = expectedVersion
        self.save = save
        self.load = load
        self.debounce = debounce
    }

    /// Opens through the pilot's file reading: `load` returns the bytes
    /// from the vault, and the expected version starts as their token.
    public static func open(load: @escaping Load, save: @escaping Save) async throws -> WhiteboardDocument {
        let data = try await load()
        let editor = BoardEditor(file: try BoardFile(data))
        return WhiteboardDocument(
            editor: editor,
            expectedVersion: versionToken(for: data),
            save: save,
            load: load
        )
    }

    /// A stable token for one set of bytes, handed to `save` as the
    /// expected version and replaced by whatever `save` returns.
    public static func versionToken(for data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return "\(data.count)-\(String(hash, radix: 16))"
    }

    /// Marks the board changed and saves half a second after the last
    /// change, cancelling any save still waiting.
    public func markChanged() {
        isDirty = true
        pending?.cancel()
        pending = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            await saveNow()
        }
    }

    /// Saves now. On a conflict the disk copy is loaded, merged with this
    /// board, and the merged result is saved instead.
    public func saveNow() async {
        pending?.cancel()
        pending = nil
        guard isDirty else { return }
        let data: Data
        do {
            data = try editor.file.encoded()
        } catch {
            fail()
            return
        }
        do {
            expectedVersion = try await save(data, expectedVersion)
            isDirty = false
            clearError()
        } catch is WhiteboardSaveConflict {
            await resolveConflict()
        } catch {
            fail()
        }
    }

    private func resolveConflict() async {
        guard let load else {
            fail()
            return
        }
        do {
            let remote = try await load()
            let remoteToken = Self.versionToken(for: remote)
            try editor.applyRemote(data: remote)
            expectedVersion = remoteToken
            let merged = try editor.file.encoded()
            expectedVersion = try await save(merged, expectedVersion)
            isDirty = false
            clearError()
        } catch {
            fail()
        }
    }

    /// Flushes a waiting save. Closing a clean board writes nothing.
    public func close() async {
        pending?.cancel()
        pending = nil
        await saveNow()
    }

    private func fail() {
        saveErrorMessage = Self.saveFailureSentence
        onSaveError?(saveErrorMessage)
    }

    private func clearError() {
        saveErrorMessage = nil
        onSaveError?(nil)
    }
}
