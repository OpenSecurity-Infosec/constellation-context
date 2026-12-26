import AppKit
import ContextDomain
import ContextStore
import Darwin
import Foundation
import InkCore
import SwiftUI

/// A board as it was read, away from the main thread.
struct FoundBoard: Sendable {
    let file: BoardFile
    let version: String
    let size: Int
    /// Why it can only be looked at, in one sentence.
    let onlyToLook: String?
}

enum BoardAnswer: Sendable { case saveCopy, keepOpen, discard }

/// What the person is asked about a board on its way out.
@MainActor
struct BoardQuestions {
    /// It can't be saved.
    var notSaved: (_ name: String) async -> BoardAnswer
    /// It is still being saved after a long time, as on a network drive that
    /// is gone. True to go without it. When the task is cancelled the save is
    /// done, and the question goes away by itself.
    var stillSaving: (_ name: String) async -> Bool
}

/// Reads and saves boards on a thread of its own.
actor BoardDisk {
    private let queue = DispatchSerialQueue(label: "context.library.board", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let locked = "This file is locked, so the board can only be looked at."
    static let inLinkedVault = "Boards in linked vaults can only be looked at for now."
    static let inHiddenFolder = "This board is in a hidden folder, so it can only be looked at."

    func load(_ url: URL) throws -> (data: Data, version: String) { try Self.read(url) }

    func apply(_ command: BoardCommand, in workspace: Workspace) throws -> SavedBoard { try workspace.apply(command) }

    /// Follows no link, and takes in no more than a board may have.
    nonisolated static func read(_ url: URL) throws -> (data: Data, version: String) {
        let file = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
        guard info.st_size <= BoardFile.maximumBytes else { throw BoardFileError.tooLarge }
        let data = try handle.read(upToCount: BoardFile.maximumBytes + 1) ?? Data()
        return (data, Workspace.boardVersion(data))
    }

    nonisolated static func find(_ url: URL, onlyToLook: String?) throws -> FoundBoard {
        let (data, version) = try read(url)
        let isLocked = !FileManager.default.isWritableFile(atPath: url.path)
        return FoundBoard(
            file: try BoardFile(data), version: version, size: data.count, onlyToLook: onlyToLook ?? (isLocked ? locked : nil))
    }
}

/// Where a board's document saves and reads. The document holds on to it, also
/// when it is still trying to save a board that no window shows any more. The
/// vault is the one the board was opened from, wherever Context is now.
@MainActor
final class BoardPlace {
    /// Relative to the vault. Another one after a rename, or a saved copy.
    var path: String
    private(set) var version: String
    /// The file Context put there last, wherever somebody moved it since.
    private(set) var identity: FileIdentity?
    /// The file on disk is another one now, because Context saved it.
    var onSaved: () -> Void = {}
    /// The board goes on in a copy.
    var onCopied: () -> Void = {}
    private let workspace: Workspace
    private let disk: BoardDisk

    init(path: String, version: String, workspace: Workspace, disk: BoardDisk) {
        (self.path, self.version, self.workspace, self.disk) = (path, version, workspace, disk)
    }

    func save(_ data: Data, _ expected: String) async throws -> String {
        do {
            let saved = try await disk.apply(.write(path: path, data: data, version: expected), in: workspace)
            (version, identity) = (saved.version, saved.identity)
            onSaved()
            return version
        } catch WorkspaceError.changedSince {
            throw WhiteboardSaveConflict()
        } catch WorkspaceError.noSuchDocument {
            // Reading it fails next, and then the document offers a copy.
            throw WhiteboardSaveConflict()
        }
    }

    func load() async throws -> (data: Data, version: String) {
        let file = try await disk.load(workspace.vault.url(forRelativePath: path))
        version = file.version
        return file
    }

    func saveCopy(_ data: Data) async throws -> WhiteboardDocument.Place {
        let copy = try await disk.apply(.writeCopy(path: path, data: data), in: workspace)
        (path, version, identity) = (copy.path, copy.version, copy.identity)
        onCopied()
        return .init(version: version, save: { try await self.save($0, $1) }, load: { try await self.load() })
    }
}

/// The board on the Library's canvas: its view, and the document that saves it.
@MainActor
final class OpenBoard {
    let container: WhiteboardContainerView
    /// Nil when it can only be looked at in another vault.
    let place: BoardPlace?
    let onlyToLook: String?
    /// The person has not moved this board yet.
    var isNew = true
    private let size: Int
    private let openedRevision: Int
    private var document: WhiteboardDocument? { container.document }
    private var editor: BoardEditor { container.boardView.editor }

    init(_ found: FoundBoard, editor known: BoardEditor?, at place: BoardPlace?, pasteboard: NSPasteboard) {
        let editor = known ?? BoardEditor(file: found.file)
        isNew = known == nil
        openedRevision = editor.revision
        (self.place, size, onlyToLook) = (place, found.size, found.onlyToLook)
        let reason = found.onlyToLook ?? (place == nil ? BoardDisk.inLinkedVault : nil)
        guard reason == nil, let place else {
            container = WhiteboardContainerView(editor: editor, pasteboard: pasteboard)
            container.showOnly(because: reason ?? "")
            return
        }
        container = WhiteboardContainerView(document: WhiteboardDocument(
            editor: editor, expectedVersion: found.version,
            save: { try await place.save($0, $1) }, load: { try await place.load() }, saveCopy: { try await place.saveCopy($0) }
        ), pasteboard: pasteboard)
    }

    // MARK: - What the person did

    /// They changed it, now or before.
    var isEdited: Bool { document != nil && editor.revision != openedRevision }
    /// Something would be lost if the view went away now.
    var isTouched: Bool {
        document != nil && !isDiscarded && (isEdited || isBusy)
    }
    /// They are drawing or typing this moment.
    private var isBusy: Bool { editor.isInteracting || container.boardView.isEditingText }
    /// It has something that isn't in the file.
    var isAhead: Bool { isTouched && (isUnsaved || isBusy) }
    var isUnsaved: Bool { document?.isDirty == true && !isDiscarded }
    private(set) var isDiscarded = false

    /// Another program changed the file. Only for a board that is edited: one
    /// that is only looked at is read again, and never written.
    func fileMayHaveChanged() { document?.fileMayHaveChanged() }

    /// Keeps what is being drawn or typed and waits until it is in the file.
    /// False when it isn't.
    func settle() async -> Bool {
        container.boardView.finishEditing()
        while isEdited {
            guard await container.close() else { return false }
            // Drawing goes on while it is saved.
            if !isAhead { break }
        }
        return true
    }

    func saveCopy() async -> Bool {
        container.boardView.finishEditing()
        return await document?.saveCopy() ?? false
    }

    /// Stops saving. What isn't in the file is lost. Doesn't wait for a save
    /// that is under way, because that may never end.
    func discard() {
        isDiscarded = true
        Task { [document] in await document?.closeWithoutSaving() }
    }

    /// To go on with, undo and all, when the person comes back and the file is
    /// still the same.
    var kept: (version: String, editor: BoardEditor)? {
        guard let place, !isUnsaved, !isDiscarded, !editor.isInteracting, size < 5_000_000 else { return nil }
        return (document?.expectedVersion ?? place.version, editor)
    }

    var camera: Camera2D {
        get { editor.camera }
        set { editor.camera = newValue }
    }
}

/// A board on the canvas, edge to edge, with its name on top.
struct BoardPane: View {
    let board: OpenBoard
    /// Knows its name, which can change while it is open.
    let host: FileHost

    var body: some View {
        ZStack(alignment: .top) {
            BoardSurface(board: board)
            FileTitle(name: host.name).allowsHitTesting(false)
        }
    }
}

private struct BoardSurface: NSViewRepresentable {
    let board: OpenBoard

    func makeNSView(context: Context) -> Holder { Holder(board) }
    func updateNSView(_ view: Holder, context: Context) {}

    /// Gives the board the keys when nothing else has them, and Tab a way out.
    final class Holder: NSView {
        private let board: WhiteboardContainerView
        private var isPlaced: Bool

        init(_ open: OpenBoard) {
            (board, isPlaced) = (open.container, !open.isNew)
            super.init(frame: .zero)
            board.setAccessibilityIdentifier("library.board")
            board.frame = bounds
            board.autoresizingMask = [.width, .height]
            addSubview(board)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        /// A drawing that begins somewhere else on the board is brought into
        /// view, or it would look empty.
        override func layout() {
            super.layout()
            guard !isPlaced, bounds.width > 1, bounds.height > 1 else { return }
            isPlaced = true
            board.layoutSubtreeIfNeeded()
            let view = board.boardView, editor = view.editor
            let seen = editor.camera.visibleWorldRect(screenSize: editor.viewportSize)
            if editor.shapes(in: seen).isEmpty, !editor.visibleElements.isEmpty { view.send(.key(.zoomFit)) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, let content = window.contentView else { return }
                if window.firstResponder === window { window.makeFirstResponder(board.boardView) }
                board.viewAfterBoard = Self.lists(in: content).last
            }
        }

        /// The notes' list comes after the sources.
        private static func lists(in view: NSView) -> [NSTableView] {
            ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(lists)
        }
    }
}
