import AppKit
import ContextDocuments
import ContextDomain
import ContextStore
import Foundation
import Observation
import SwiftUI

/// Where one code file reads and saves. Saving is a typed command applied
/// through the vault's `Workspace`, joined to the version that was read, so
/// a file another program changed is never overwritten.
@MainActor
struct CodeIO {
    var load: @MainActor () async -> CodeDisk.Loaded?
    /// Saves `data` over the file if it still is `version`; returns the new version.
    var save: @MainActor (_ data: Data, _ version: String) async throws -> String
    /// Puts `data` in a new file beside this one; returns its name and its
    /// path in the vault.
    var copy: @MainActor (_ data: Data) async throws -> (name: String, path: String)
    /// The same file, saved now and on this thread: for the moment the app quits.
    var saveBeforeQuit: (@MainActor (_ data: Data, _ version: String) throws -> String)?
    /// A new file beside this one, also written now: when the app quits and the
    /// file itself was changed by another program.
    var copyBeforeQuit: (@MainActor (_ data: Data) throws -> Void)?
    /// True when the file is not there any more.
    var isGone: @MainActor () -> Bool = { false }
    /// The io of the file at this vault path: where typing goes on after the
    /// original was deleted, or changed into something that can't be shown.
    var elsewhere: (@MainActor (_ path: String) -> CodeIO)?

    static func vault(_ workspace: Workspace, path: String, url: URL) -> CodeIO {
        let disk = BoardDisk()
        return CodeIO(
            load: { await Task.detached { try? CodeDisk.read(url) }.value },
            save: { data, version in try await disk.apply(.write(path: path, data: data, version: version), in: workspace).version },
            copy: { data in
                let copy = try await disk.apply(.writeCopy(path: path, data: data), in: workspace)
                return ((copy.path as NSString).lastPathComponent, copy.path)
            },
            saveBeforeQuit: { data, version in try workspace.apply(.write(path: path, data: data, version: version)).version },
            copyBeforeQuit: { data in _ = try workspace.apply(.writeCopy(path: path, data: data)) },
            isGone: { var info = stat(); return lstat(url.path, &info) != 0 && errno == ENOENT },
            elsewhere: { vault(workspace, path: $0, url: workspace.vault.url(forRelativePath: $0)) })
    }
}

/// The open code file: its text as the page has it, what is on disk, what
/// the check found, and what to tell the person. It does not know the page.
@MainActor
@Observable
final class CodeFileModel {
    let name: String
    let language: CodeLanguage
    /// One sentence when the file can't be changed here.
    let onlyToLook: String?
    /// What the person sees at the foot of the page, if anything.
    private(set) var status: String?
    private(set) var report = CodeReport.none
    private(set) var text: String

    /// How long after the last key the file is saved, and the check run.
    @ObservationIgnored var saveDelay = Duration.milliseconds(700)
    @ObservationIgnored var checkDelay = Duration.milliseconds(250)
    /// The page shows another text: the file changed outside.
    @ObservationIgnored var onAdopt: (String) -> Void = { _ in }
    /// The report is new.
    @ObservationIgnored var onReport: () -> Void = {}

    @ObservationIgnored private var io: CodeIO?
    @ObservationIgnored private var version: String
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let center: NotificationCenter
    /// The text last put in a file beside this one, so it is never put twice.
    @ObservationIgnored private var keptVersion: String?
    /// What a save under way is writing: the file may already be this.
    @ObservationIgnored private var writingVersion: String?

    /// `center` is where the app says it is quitting or going to the back.
    init(
        name: String, language: CodeLanguage, loaded: CodeDisk.Loaded, onlyToLook: String?, io: CodeIO?,
        center: NotificationCenter = .default
    ) {
        (self.name, self.language, self.onlyToLook) = (name, language, onlyToLook)
        (text, version) = (loaded.text, loaded.version)
        self.io = onlyToLook == nil ? io : nil
        self.center = center
        status = onlyToLook
        check()
        guard self.io != nil else { return }
        // Typing waits 700 ms before it is saved; leaving the app must not lose it.
        observers = [
            center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.flushForQuit() }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { guard let self else { return }; Task { await self.saveNow() } }
            },
        ]
    }

    /// The app is quitting: what is typed goes to the file now, on this
    /// thread, because there is no later. A save may be under way, so the file
    /// may be the version that was read or the one being written. A file that
    /// another program changed is left alone, and the text goes beside it.
    func flushForQuit() {
        guard let io, let quick = io.saveBeforeQuit else { return }
        timer?.cancel()
        let data = Data(text.utf8)
        let typed = Workspace.boardVersion(data)
        guard typed != version, typed != keptVersion else { return }
        for known in [version, writingVersion].compactMap({ $0 }) {
            if let saved = try? quick(data, known) {
                version = saved
                return
            }
        }
        if (try? io.copyBeforeQuit?(data)) != nil { keptVersion = typed }
    }

    var isEditable: Bool { io != nil }
    /// The text is not what is on disk yet.
    var isDirty: Bool { Workspace.boardVersion(Data(text.utf8)) != version }
    var canFormat: Bool { language == .json && isEditable }

    // MARK: - Typing

    /// The page says `new` now.
    func typed(_ new: String) {
        guard new != text else { return }
        text = new
        generation += 1
        // Marks of the old text are dropped, but the page is told only when
        // there were some; every key would otherwise cost a repaint.
        if !report.isEmpty {
            report = .none
            onReport()
        }
        check()
        guard io != nil else { return }
        timer?.cancel()
        timer = Task { [weak self, saveDelay] in
            guard (try? await Task.sleep(for: saveDelay)) != nil else { return }
            await self?.saveNow()
        }
    }

    // MARK: - Check

    private func check() {
        checking?.cancel()
        guard language == .json else { return }
        let (current, language, name, wait, mine) = (text, language, name, checkDelay, generation)
        checking = Task { [weak self] in
            guard (try? await Task.sleep(for: wait)) != nil else { return }
            let found = await Task.detached(priority: .userInitiated) { CodeReport.check(current, language: language, fileName: name) }.value
            guard let self, !Task.isCancelled, mine == generation else { return }
            report = found
            onReport()
        }
    }

    /// Runs the check now and waits for it.
    func checkNow() async {
        checking?.cancel()
        guard language == .json else { return }
        let (current, language, name) = (text, language, name)
        report = await Task.detached { CodeReport.check(current, language: language, fileName: name) }.value
        onReport()
    }

    // MARK: - Save

    /// Saves what is typed, after any save under way. A text that is the file's
    /// own bytes writes nothing.
    func saveNow() async {
        timer?.cancel()
        let previous = saving
        let task = Task { [self] in
            await previous?.value
            await write()
        }
        saving = task
        await task.value
    }

    private func write() async {
        guard let io else { return }
        let current = text
        let data = Data(current.utf8)
        guard Workspace.boardVersion(data) != version else { return }
        // What is typed was already kept in a file of its own.
        if Workspace.boardVersion(data) == keptVersion { return }
        writingVersion = Workspace.boardVersion(data)
        defer { writingVersion = nil }
        do {
            version = try await io.save(data, version)
            if status != nil, text == current { status = nil }
        } catch WorkspaceError.changedSince, WorkspaceError.noSuchDocument {
            await keepAside(data)
        } catch {
            status = "Context couldn’t save this file. What you typed is still here."
        }
    }

    /// The file is not what it was when it was read, so what was typed goes in
    /// a file of its own, and the page shows what is on disk. Nothing is lost.
    /// When the file is gone, or became something that can't be shown, typing
    /// goes on in the new file, so that one burst of typing makes one copy.
    private func keepAside(_ data: Data) async {
        guard let io else { return }
        let kept = Workspace.boardVersion(data)
        let copied: (name: String, path: String)
        do { copied = try await io.copy(data) } catch {
            status = "Another program changed this file, and Context couldn’t keep your version. It is still here, unsaved."
            return
        }
        keptVersion = kept
        guard let now = await io.load() else {
            let gone = io.isGone()
            if let elsewhere = io.elsewhere {
                self.io = elsewhere(copied.path)
                version = kept
            }
            status = gone
                ? "This file was deleted or moved. Your text is saved as “\(copied.name)”, and typing goes on there."
                : "This file changed outside Context into something that can’t be shown here. Your text is saved as “\(copied.name)”, and typing goes on there."
            return
        }
        status = "This file changed outside Context. Your version is saved as “\(copied.name)”."
        adopt(now)
    }

    private func adopt(_ loaded: CodeDisk.Loaded) {
        version = loaded.version
        guard loaded.text != text else { return }
        text = loaded.text
        generation += 1
        report = .none
        onAdopt(loaded.text)
        check()
    }

    /// The file may have changed: the host saw it. What this model saved
    /// itself is not news, and a change under unsaved typing is kept aside.
    func refresh() async {
        guard let io, !isClosed else { return }
        await saving?.value
        guard let now = await io.load(), now.version != version else { return }
        if isDirty { await keepAside(Data(text.utf8)) } else { adopt(now) }
    }

    func close() async {
        isClosed = true
        timer?.cancel()
        checking?.cancel()
        observers.forEach(center.removeObserver)
        observers = []
        await saveNow()
    }

    // MARK: - Format

    enum Formatted: Equatable {
        case text(String)
        /// The reason, which is also what the problem mark says.
        case refused(String)
        case unavailable
    }

    /// The text laid out again; only the white space between tokens changes.
    /// `current` is what the page says, when that is newer than `text`.
    func formatted(_ current: String? = nil) -> Formatted {
        guard canFormat else { return .unavailable }
        do { return .text(try JSONFormat.format(current ?? text, variant: JSONVariant(fileName: name))) } catch { return .refused(error.message) }
    }
}

/// The pane for `.code` files, in the Library's maker table.
@MainActor
enum CodeFilePane {
    static func install() { FilePaneMakers.table[.code] = { make($0, $1) } }

    /// Nil leaves the file to the facts page: a language that has no colors, a
    /// file too large, or one that is not UTF-8 text.
    static func make(_ file: FoundFile, _ host: FileHost) -> FilePane? {
        guard let language = (try? DocumentRecognizer.recognize(file.url))?.language,
              let loaded = try? CodeDisk.read(file.url) else { return nil }
        let workspace = host.openPlace?.workspace
        let path = workspace?.vault.relativePath(of: file.url)
        let model = CodeFileModel(
            name: file.name, language: language, loaded: loaded,
            onlyToLook: CodeDisk.onlyToLook(path: path, url: file.url, hasWorkspace: workspace != nil),
            io: workspace.flatMap { workspace in path.map { CodeIO.vault(workspace, path: $0, url: file.url) } })
        return pane(model)
    }

    static func pane(_ model: CodeFileModel) -> FilePane {
        FilePane(
            view: AnyView(CodeFileView(model: model)),
            refresh: { await model.refresh() },
            close: { await model.close() })
    }
}

struct CodeFileView: View {
    let model: CodeFileModel

    var body: some View {
        VStack(spacing: 0) {
            FileTitle(name: model.name)
            CodeTextHost(model: model)
            if let status = model.status {
                Text(status)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.ctx(.secondary))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .accessibilityIdentifier("library.code.status")
            }
        }
    }
}
