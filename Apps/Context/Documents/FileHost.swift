import AppKit
import ContextDocuments
import ContextDomain
import ContextStore
import ContextVault
import Darwin
import Foundation
import InkCore
import Observation
import UniformTypeIdentifiers

/// A file as it was when it was opened.
struct FoundFile: Sendable {
    /// What had to be read before it can be shown. Big files are read whole
    /// only for these.
    enum Content: Sendable {
        case nothing
        case quickLook(DocumentFile)
        case pdf(OpenedDocument, pageSizes: [CGSize])
        case picture(OpenedDocument, PagePicture)
        case board(FoundBoard)
        /// It can't be shown, and why in one sentence.
        case problem(String)
    }

    private(set) var url: URL
    let format: DocumentFormat
    let size: Int
    private(set) var content: Content
    /// The app to open it in. Nil means it is only pointed out in the Finder.
    let app: URL?
    let outsideTitle: String
    fileprivate var watch: FileWatch?
    fileprivate var version: FileVersion?

    var name: String { url.lastPathComponent }
    var problem: String? { if case .problem(let sentence) = content { sentence } else { nil } }

    /// The same board after it was saved or renamed. What was read of it is
    /// with the board by now.
    fileprivate func at(_ url: URL, _ watch: FileWatch?) -> FoundFile {
        var file = self
        (file.url, file.content, file.watch) = (url, .nothing, watch)
        file.version = watch?.version ?? FileVersion(at: url.path)
        return file
    }

    @MainActor var summary: String { QuickLookPane.summary(name: name, kind: format.kind, size: size) }
}

struct FileVersion: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modified: [Int]

    init?(at path: String) {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        self.init(info)
    }

    init(_ info: stat) {
        (device, inode, size) = (info.st_dev, info.st_ino, info.st_size)
        modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
    }

    func isSameFile(as other: FileVersion) -> Bool { device == other.device && inode == other.inode }
}

/// Hears of changes to one file, and knows where it went. The handle it holds
/// can't read or write.
final class FileWatch: Sendable {
    private let descriptor: Int32
    private let source: any DispatchSourceFileSystemObject
    let version: FileVersion

    init?(_ path: String, onChange: @escaping @Sendable () -> Void) {
        let descriptor = open(path, O_EVTONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            Darwin.close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        version = FileVersion(info)
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename, .revoke, .link],
            queue: DispatchQueue(label: "context.file-watch"))
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { Darwin.close(descriptor) }
        source.activate()
    }

    deinit { source.cancel() }

    /// Where the file is now. Nil when it is deleted.
    var place: String? {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_nlink > 0 else { return nil }
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &path) == 0 else { return nil }
        return String(decoding: path.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// Looks at files for the host, on a thread of its own.
actor FileFinder {
    private let queue = DispatchSerialQueue(label: "context.library.open", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    enum Place: Equatable, Sendable {
        case same
        case changed
        /// Now at this path in the vault.
        case moved(String)
        case gone
    }

    struct OwnData: Error {}

    private let own: OwnDatabases
    private let helper: ReaderHelper

    init(own: OwnDatabases, helper: ReaderHelper = ReaderHelper()) { (self.own, self.helper) = (own, helper) }

    /// Runs what others wrote on this thread, too: hashing a file keeps one
    /// busy, and Swift has few to share.
    private final class Executor: TaskExecutor {
        let queue: DispatchSerialQueue
        init(_ queue: DispatchSerialQueue) { self.queue = queue }

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
        }
    }

    /// PDFs and pictures are opened by the helper alone (ADR-0003).
    private func content(of url: URL, _ format: DocumentFormat, onlyToLook: String?) async throws -> FoundFile.Content {
        do {
            switch format.kind {
            case .word:
                let isPreviewed = await QuickLookPane.canPreview(name: url.lastPathComponent, format: format)
                return isPreviewed ? .quickLook(try DocumentFile(reading: url)) : .nothing
            case .pdf, .image:
                let readers = DocumentRegistry([PDFReader(helper: helper), ImageReader(helper: helper)])
                let document = try await withTaskExecutorPreference(Executor(queue)) { try await readers.open(url) }
                if format.kind == .pdf { return .pdf(document, pageSizes: try await helper.pageSizes(of: document)) }
                return .picture(document, try await helper.picture(ofPage: 1, in: document, longSide: PagePicture.maxLongSide))
            case .board: return .board(try BoardDisk.find(url, onlyToLook: onlyToLook))
            case .note, .text, .code, .table, .other: return .nothing
            }
        } catch let error as BoardFileError {
            return .problem(error.errorDescription ?? "Context can’t open this file.")
        } catch let error as VisualDocumentError { return .problem(error.message) }
    }

    func find(_ url: URL, onlyToLook: String? = nil, onChange: @escaping @Sendable () -> Void) async throws -> FoundFile {
        try Task.checkCancellation()
        var info = stat()
        if lstat(url.path, &info) == 0, own.contain(url.lastPathComponent, info) { throw OwnData() }
        // Listening starts before reading, so nothing falls between the two.
        let watch = FileWatch(url.path, onChange: onChange)
        let format = try DocumentRecognizer.recognize(url).format
        guard let version = watch?.version ?? FileVersion(at: url.path) else { throw DocumentError.notFound }
        let content = try await content(of: url, format, onlyToLook: onlyToLook)
        // The name and the bytes agree.
        let isWhatItSays = await QuickLookPane.canPreview(name: url.lastPathComponent, format: format)
        let app = isWhatItSays || Self.isHarmless(url.pathExtension, at: url) ? Self.app(for: url, isWord: format == .docx) : nil
        var title = "Reveal in Finder"
        if let app {
            title = await QuickLookPane.title(
                isWord: app.isWord, defaultAppName: (app.url.lastPathComponent as NSString).deletingPathExtension)
        }
        return FoundFile(
            url: url, format: format, size: Int(version.size), content: content, app: app?.url,
            outsideTitle: title, watch: watch, version: version)
    }

    /// Files that an app shows or plays. Anything else could be run by the app
    /// that opens it, as a script is by Terminal, so it is only pointed out.
    ///
    /// The extension alone is not enough, and macro-capable Office formats
    /// never qualify: the bytes must look like the kind the name claims, or
    /// a script or program under a media or spreadsheet name would be
    /// handed to the app that handles that name.
    private static func isHarmless(_ ending: String, at url: URL) -> Bool {
        let ext = ending.lowercased()
        let macroCapable: Set<String> = [
            "docm", "dotm", "xlsm", "xltm", "xlam", "xlsb", "pptm", "potm", "ppsm", "sldm", "ppam",
            "doc", "dot", "xls", "xlt", "xla", "ppt", "pps", "pot", "ppa",
        ]
        guard !macroCapable.contains(ext), let type = UTType(filenameExtension: ext) else { return false }
        let head = headBytes(of: url)
        if type.conforms(to: .spreadsheet) || type.conforms(to: .presentation) {
            // Zip-based Office/OpenDocument only; the legacy binary formats
            // above can carry macros.
            return head.starts(with: [0x50, 0x4B, 0x03, 0x04])
        }
        guard type.conforms(to: .audiovisualContent) else { return false }
        return Self.looksLikeMedia(head)
    }

    /// The first bytes of a regular file, without following a link. Empty
    /// when it cannot be read, which fails every check above.
    private static func headBytes(of url: URL) -> [UInt8] {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return [] }
        defer { Darwin.close(descriptor) }
        var buffer = [UInt8](repeating: 0, count: 16)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        guard count > 0 else { return [] }
        return Array(buffer[..<count])
    }

    /// Container and codec signatures for the media kinds an app plays.
    /// Bytes that match none of these — a program, a page, a script — are
    /// not handed to that app whatever the name says.
    private static func looksLikeMedia(_ head: [UInt8]) -> Bool {
        func at(_ offset: Int, _ text: String) -> Bool { head.dropFirst(offset).starts(with: Array(text.utf8)) }
        if head.count >= 8, ["ftyp", "moov", "mdat", "free", "skip", "styp"].contains(where: { at(4, $0) }) { return true }
        if at(0, "RIFF") || at(0, "FORM") || at(0, "OggS") || at(0, "fLaC") || at(0, "ID3") || at(0, "ADIF") || at(0, "MThd") { return true }
        if head.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return true } // WebM/Matroska EBML
        // An MP3 frame sync.
        return head.count >= 2 && head[0] == 0xFF && head[1] & 0xE0 == 0xE0
    }

    private static func app(for url: URL, isWord: Bool) -> (url: URL, isWord: Bool)? {
        if isWord, let word = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.Word") { return (word, true) }
        return NSWorkspace.shared.urlForApplication(toOpen: url).map { ($0, false) }
    }

    /// Is it still the kind of file it was when the button was drawn?
    func isStill(_ file: FoundFile) -> Bool {
        (try? DocumentRecognizer.recognize(file.url).format) == file.format
    }

    /// Listens to the file that is there now, and says what is in it. When
    /// there is none, somebody moved the one Context `saved` before anything
    /// listened to it: that one is listened to, so its new place is known.
    func renew(
        _ file: FoundFile, at url: URL, saved: FileIdentity?, onChange: @escaping @Sendable () -> Void
    ) -> (file: FoundFile, version: String?, isThere: Bool) {
        let here = FileWatch(url.path, onChange: onChange)
        let watch = here ?? saved.flatMap { FileWatch($0.path, onChange: onChange) }
        return (file.at(url, watch), (try? BoardDisk.read(url))?.version, here != nil)
    }

    /// What became of an open file. A file of a linked vault isn't followed.
    func place(of file: FoundFile, in vault: BaseVault?) -> Place {
        let there = FileVersion(at: file.url.path)
        let place = file.watch?.place
        if let there {
            // Only the case of a letter may differ, and it is still the file.
            if let place, let version = file.version, there.isSameFile(as: version), (place as NSString).lastPathComponent != file.name,
               let path = vault.flatMap({ Self.visible(place, in: $0) }) { return .moved(path) }
            return there == file.version ? .same : .changed
        }
        return place.flatMap { place in vault.flatMap { Self.visible(place, in: $0) } }.map(Place.moved) ?? .gone
    }

    private static func visible(_ place: String, in vault: BaseVault) -> String? {
        guard let path = vault.relativePath(of: URL(fileURLWithPath: place)),
              !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
        return path
    }
}

/// Shows one file of the base vault at a time and follows it. Opening another
/// one, or none, closes what the last one held.
@MainActor
@Observable
final class FileHost {
    private(set) var name = ""
    /// Nil until the open file has been looked at.
    private(set) var kind: ContextDomain.DocumentKind?
    private(set) var pane: FilePane?
    /// Changes with each new pane.
    private(set) var shown = 0
    /// Instead of a pane, in one sentence.
    private(set) var message: String?
    /// Where the open file is, for a pane that edits it. The workspace is nil
    /// in a linked vault, where nothing is written.
    var openPlace: (url: URL, workspace: Workspace?)? { place.map { ($0.url, $0.workspace) } }
    /// Reading takes long enough to say so. A long scan can take minutes.
    private(set) var isSlow = false
    /// It is slow because macOS is still getting text recognition ready.
    private(set) var isGettingReady = false

    private(set) var isOpen = false
    /// The card of an ask reaches up into the window's header, which gives way
    /// to it until it goes.
    var isUnderCard = false
    /// The open file has a watch on it that is not being replaced. A change
    /// in between is only found by looking.
    var isListening: Bool { file?.watch != nil && !isRenewing }
    /// What AIs get of the open file, and the marks on its pages.
    let marks = AIReadingModel()

    /// How far reading is, for the side panel. PDFs and pictures take long
    /// to read, so it uses what the pane has.
    var reading: AIReadingModel.FileReading {
        if let message { return .failed(message) }
        guard pane != nil else { return .reading }
        switch file?.content {
        case .pdf(let document, _)?, .picture(let document, _)?: return .read(document)
        case .problem(let sentence)? where [.pdf, .image].contains(file?.format.kind): return .failed(sentence)
        default: return .read(nil)
        }
    }

    /// The open file can be read, or it turned out that it can't be.
    @ObservationIgnored var onShown: () -> Void = {}
    /// The open board has another path, and stays as it is on the canvas.
    @ObservationIgnored var onFollowed: (String) -> Void = { _ in }
    /// Where a board's copies go. Tests give it one of their own.
    @ObservationIgnored var pasteboard: () -> NSPasteboard = { .general }
    /// It has another path in the vault now.
    @ObservationIgnored var onMoved: (String) -> Void = { _ in }
    /// Something happened to it, so a list may be out of date.
    @ObservationIgnored var onChanged: () -> Void = {}
    @ObservationIgnored var openInApp: (_ file: URL, _ app: URL) -> Void = { file, app in
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
    @ObservationIgnored var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    /// A changing file is read again once it is quiet for so long, and at the
    /// latest after `longestWait`.
    private static let quiet = Duration.milliseconds(500)
    private static let longestWait = Duration.seconds(5)

    @ObservationIgnored private let finder: FileFinder
    private struct Place {
        var url: URL
        /// Nil in a linked vault, where nothing is written.
        var workspace: Workspace?
        var onlyToLook: String?
    }

    /// The open PDF, to make its pages ready for an AI. Nil for another file,
    /// and in a linked vault, where nothing can be left out.
    var pages: PageForAI? {
        guard let document = pane?.pdf?.document, let place, let vault = place.workspace?.vault, let path = vault.relativePath(of: place.url) else { return nil }
        return PageForAI(document: document, path: path, vault: vault, limits: marks.pdf.limits)
    }

    /// How long a save may take before the person is asked, and how long after
    /// "Keep Waiting" they are asked again.
    @ObservationIgnored var patience = (first: Duration.seconds(5), again: Duration.seconds(30))
    /// The last boards, to go on with where the person left them.
    @ObservationIgnored private var kept: [(url: URL, version: String, editor: BoardEditor)] = []
    @ObservationIgnored private var isRenewing = false
    @ObservationIgnored private var needsRenewing = false
    @ObservationIgnored private var place: Place? { didSet { isOpen = place != nil } }
    @ObservationIgnored private var file: FoundFile? { didSet { if kind != file?.format.kind { kind = file?.format.kind } } }
    /// The log of a database, where other programs write first.
    @ObservationIgnored private var log: FileWatch?
    @ObservationIgnored private var number = 0
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var firstChange: ContinuousClock.Instant?
    @ObservationIgnored private var isLooking = false
    @ObservationIgnored private var hasMissed = false
    @ObservationIgnored private var lastRead = Duration.zero

    init(own: OwnDatabases = .standard, helper: ReaderHelper = ReaderHelper()) { finder = FileFinder(own: own, helper: helper) }

    func open(_ path: String, in workspace: Workspace) {
        open(Place(url: workspace.vault.url(forRelativePath: path), workspace: workspace))
    }

    var slowSentence: String {
        isGettingReady ? "Context is getting ready to read pictures on this Mac. This can take a few minutes."
            : "Context is reading this file. A long scan can take a few minutes."
    }

    /// A board of a linked vault.
    func openLinked(_ url: URL) { open(Place(url: url, onlyToLook: BoardDisk.inLinkedVault)) }

    private func open(_ next: Place) {
        close()
        let url = next.url
        place = next
        name = url.lastPathComponent
        read(certain: false)
    }

    /// A board that isn't saved yet goes on saving itself. Wait for `settle`
    /// first, to be able to ask when it can't.
    func close() {
        number += 1
        if let url = place?.url, let board = pane?.board?.kept {
            kept.removeAll { $0.url == url }
            kept = kept.suffix(4) + [(url, board.version, board.editor)]
        }
        opening?.cancel()
        waiting?.cancel()
        (opening, waiting, firstChange, log, file, place) = (nil, nil, nil, nil, nil, nil)
        (isLooking, hasMissed, isSlow, isRenewing, needsRenewing) = (false, false, false, false, false)
        (name, message) = ("", nil)
        drop()
    }

    private func drop() {
        guard let old = pane else { return }
        pane = nil
        Task { await old.close() }
    }

    /// Opens the file, or opens it again after a change. `certain` when a
    /// second look has been taken already.
    private func read(certain: Bool) {
        guard let place else { return }
        opening?.cancel()
        let current = number
        opening = Task { [finder, weak self] in
            let type = UTType(filenameExtension: place.url.pathExtension)
            let needsVision = type?.conforms(to: .image) == true || type?.conforms(to: .pdf) == true
            let slow = Task {
                while (try? await Task.sleep(for: .seconds(1))) != nil, !Task.isCancelled, let self, current == self.number {
                    self.isSlow = true
                    self.isGettingReady = needsVision && ReaderHelper.isGettingReady
                }
            }
            defer {
                slow.cancel()
                if let self, current == self.number { self.isSlow = false }
            }
            do {
                let found = try await finder.find(place.url, onlyToLook: place.onlyToLook) { [weak self] in
                    Task { @MainActor in self?.changed(current) }
                }
                guard let self, current == self.number, !Task.isCancelled, place.url == self.place?.url else { return }
                await self.show(found)
            } catch is CancellationError {
            } catch {
                guard let self, current == self.number, !Task.isCancelled, place.url == self.place?.url else { return }
                // It is written while it is read. Its writer will be done soon.
                if !certain, error as? DocumentError == .changedWhileReading {
                    try? await Task.sleep(for: .seconds(1))
                    guard current == self.number, !Task.isCancelled else { return }
                    return self.read(certain: true)
                }
                guard await self.pageMayGo(from: place.url), !Task.isCancelled else { return }
                self.say(error is FileFinder.OwnData
                    ? "This is one of Context’s own databases, so it doesn’t open here."
                    : (error as? DocumentError)?.message ?? "Context can’t open this file.")
            }
        }
    }

    private func say(_ sentence: String) {
        if keepsBoard() { return }
        (file, log) = (nil, nil)
        drop()
        message = sentence
        onShown()
    }

    private func show(_ found: FoundFile) async {
        let current = number
        if let board = pane?.board, case .board(let new) = found.content {
            if keepsBoard() { return }
            file = found.at(found.url, found.watch)
            if new.version == board.place?.version, new.onlyToLook == board.onlyToLook { return }
        }
        let isSameKind = file?.format == found.format
        if !isSameKind {
            guard await pageMayGo(from: found.url), !Task.isCancelled else { return }
        }
        file = found
        message = nil
        log = found.format == .sqlite ? FileWatch(found.url.path + "-wal") { [weak self] in
            Task { @MainActor in self?.changed(current) }
        } : nil
        if isSameKind, let refresh = pane?.refresh {
            let start = ContinuousClock.now
            if await refresh() {
                lastRead = .now - start
                return onShown()
            }
            guard await pageMayGo(from: found.url), !Task.isCancelled else { return }
        }
        let camera = pane?.board?.camera
        drop()
        shown += 1
        pane = FilePane.make(for: found, marks: marks, openOutside: { [weak self] in self?.openOutside() },
                             onRetry: { [weak self] in self?.retry() }, host: self,
                             board: { board($0, camera: camera) })
        if pane?.board != nil { file = found.at(found.url, found.watch) }
        onShown()
    }

    // MARK: - Boards

    private func board(_ found: FoundBoard, camera: Camera2D?) -> FilePane {
        let url = place?.url
        let old = kept.first { $0.url == url && $0.version == found.version }?.editor
        kept.removeAll { $0.url == url }
        let workspace = place?.workspace
        // Writes already refuse hidden places (BoardCommand.boardURL); the
        // board must not offer editing there either, trash included.
        let relative = url.flatMap { workspace?.vault.relativePath(of: $0) }
        let inHidden = relative?.split(separator: "/").contains { $0.hasPrefix(".") } == true
        let found = inHidden
            ? FoundBoard(file: found.file, version: found.version, size: found.size, onlyToLook: BoardDisk.inHiddenFolder)
            : found
        let board = OpenBoard(
            found, editor: old,
            at: inHidden ? nil : workspace.map { BoardPlace(path: url.flatMap($0.vault.relativePath) ?? "", version: found.version, workspace: $0, disk: BoardDisk()) },
            pasteboard: pasteboard())
        if let camera { (board.camera, board.isNew) = (camera, false) }
        board.place?.onSaved = { [weak self, weak board] in
            guard let self, let board, pane?.board === board else { return }
            renew()
            onChanged()
        }
        board.place?.onCopied = { [weak self, weak board] in
            guard let self, let board, pane?.board === board, let path = board.place?.path else { return }
            follow(path)
            onChanged()
        }
        return .board(board, in: self)
    }

    /// The board on the canvas has to be saved, or at least looked after,
    /// before it goes.
    var boardMustSettle: Bool { pane?.board?.isTouched == true }

    /// The same, or marks are being saved, which takes a moment.
    var mustSettle: Bool { boardMustSettle || marks.mustSettle }

    /// Saves the board. When that can't be, or takes too long, the person says
    /// what to do. True when it may go.
    func settle(_ ask: BoardQuestions) async -> Bool {
        guard let board = pane?.board, board.isTouched else { return true }
        if await finishes(board, ask, board.settle) { return true }
        switch await ask.notSaved(name) {
        case .saveCopy: return await finishes(board, ask, board.saveCopy)
        case .keepOpen: return false
        case .discard:
            board.discard()
            return true
        }
    }

    /// Waits for a save, but not for ever. True when it worked, or when the
    /// person goes without it.
    private func finishes(_ board: OpenBoard, _ ask: BoardQuestions, _ save: @escaping @MainActor () async -> Bool) async -> Bool {
        let saving = Task { await save() }
        var wait = patience.first
        while true {
            if let isSaved = await Self.first(of: saving, or: { try? await Task.sleep(for: wait) }) { return isSaved }
            let question = Task { await ask.stillSaving(name) }
            if let isSaved = await Self.first(of: saving, or: { _ = await question.value }) {
                question.cancel()
                _ = await question.value
                return isSaved
            }
            if await question.value {
                board.discard()
                return true
            }
            wait = patience.again
        }
    }

    /// The save's answer, or nil when `other` ends first. The save goes on.
    private static func first(of saving: Task<Bool, Never>, or other: @escaping @MainActor () async -> Void) async -> Bool? {
        let (answers, end) = AsyncStream.makeStream(of: Bool?.self)
        let watch = Task { end.yield(await saving.value) }
        let timer = Task {
            await other()
            end.yield(nil)
        }
        defer {
            watch.cancel()
            timer.cancel()
        }
        for await answer in answers { return answer }
        return nil
    }

    /// Another vault.
    func forget() { kept = [] }

    /// What the person is doing on a board isn't taken from them because the
    /// file changed or went away.
    private func keepsBoard() -> Bool {
        guard let board = pane?.board, board.isTouched else { return false }
        if board.isEdited {
            board.fileMayHaveChanged()
            renew()
        } else {
            changed(number) // Look again when they are done.
        }
        return true
    }

    /// Before a page goes because its file is gone or another kind: what was
    /// typed is put in a file. False when the page stays, because typing goes
    /// on in a copy or nothing takes it, and when another file is open by now.
    private func pageMayGo(from url: URL) async -> Bool {
        let current = number
        if let settle = pane?.settle, await !settle() { return false }
        return current == number && url == place?.url
    }

    /// For the page that is being made: it calls this with the path of the
    /// copy that typing goes on in, and that is the open file from then on.
    func follower() -> (String) -> Void {
        let current = number
        return { [weak self] path in
            guard let self, current == number else { return }
            follow(path)
            onChanged()
        }
    }

    private func follow(_ path: String) {
        guard let workspace = place?.workspace else { return }
        let url = workspace.vault.url(forRelativePath: path)
        place?.url = url
        pane?.board?.place?.path = path
        name = url.lastPathComponent
        renew()
        onFollowed(path)
    }

    /// Every save puts a new file in the old one's place, so the watch goes
    /// along. Should somebody have saved in between, the board joins that.
    private func renew() {
        guard let file, let url = place?.url else { return }
        guard !isRenewing else { return needsRenewing = true }
        (isRenewing, needsRenewing) = (true, false)
        let current = number, saved = pane?.board?.place?.identity
        Task { [finder] in
            let (next, version, isThere) = await finder.renew(file, at: url, saved: saved) { [weak self] in
                Task { @MainActor in self?.changed(current) }
            }
            guard current == number else { return }
            isRenewing = false
            self.file = next
            if needsRenewing { return renew() }
            // The file was moved or deleted before the watch was put on it,
            // and no notice of that will ever come. Look now.
            if !isThere { changed(current) }
            if let board = pane?.board, let version, version != board.place?.version { board.fileMayHaveChanged() }
        }
    }

    /// Reads the open file again because the person asked, for example when
    /// text recognition was not ready the first time.
    func retry() {
        guard place != nil else { return }
        read(certain: true)
    }

    // MARK: - Following it

    /// Something may have changed: the window came forward, or a watcher of
    /// the vault says so.
    func check() {
        // The file's own watch has said so already.
        guard place != nil, waiting == nil else { return }
        look(certain: false, hasEvent: false)
    }

    private func changed(_ from: Int) {
        guard from == number else { return }
        let now = ContinuousClock.now
        let first = firstChange ?? now
        firstChange = first
        // A file that takes long to read is read less often.
        let quiet = max(Self.quiet, lastRead * 3)
        let wait = min(quiet, max(.zero, first + max(Self.longestWait, quiet) - now))
        waiting?.cancel()
        waiting = Task { [weak self] in
            guard (try? await Task.sleep(for: wait)) != nil, let self, from == self.number else { return }
            (self.firstChange, self.waiting) = (nil, nil)
            self.look(certain: false, hasEvent: true)
        }
    }

    private func look(certain: Bool, hasEvent: Bool) {
        guard let place else { return }
        guard let file else {
            // It wasn't there or couldn't be read. Perhaps now.
            if pane == nil, message != nil { read(certain: false) }
            return
        }
        guard !isLooking else { return hasMissed = true }
        isLooking = true
        let current = number
        Task { [finder] in
            let found = await finder.place(of: file, in: place.workspace?.vault)
            guard current == number else { return }
            switch found {
            // The page went on in another file meanwhile, and is told of that one.
            case _ where place.url != self.place?.url || file.url != place.url: break
            // A database's changes may be in its log only.
            case .same where !hasEvent || file.format != .sqlite: break
            case .same, .changed:
                if keepsBoard() { break }
                read(certain: false)
                await opening?.value
                guard current == number else { return }
                onChanged()
            case .moved(let path) where pane?.board != nil:
                follow(path)
                onChanged()
            case .moved(let path):
                // Done looking before the move is passed on: the selection
                // may stay as it is, and nothing else would reset this.
                isLooking = false
                hasMissed = false
                onChanged()
                return onMoved(path)
            case .gone where !certain:
                // Some programs take a file away before they put the new one there.
                try? await Task.sleep(for: .seconds(1))
                guard current == number else { return }
                isLooking = false
                return look(certain: true, hasEvent: hasEvent)
            case .gone:
                if pane?.board?.isAhead == true {
                    _ = keepsBoard()
                    break
                }
                guard await pageMayGo(from: place.url) else {
                    guard current == number else { return }
                    break
                }
                pane?.board?.discard()
                say("This file was deleted or moved out of your vault.")
                onChanged()
            }
            isLooking = false
            if hasMissed {
                hasMissed = false
                look(certain: false, hasEvent: true)
            }
        }
    }

    // MARK: - Outside Context

    private func openOutside() {
        guard let file else { return }
        guard let app = file.app else { return reveal(file.url) }
        let current = number
        Task { [finder] in
            // A file that became something else since isn't handed on.
            guard await finder.isStill(file), current == number else { return check() }
            openInApp(file.url, app)
        }
    }
}
