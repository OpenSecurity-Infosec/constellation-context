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
    /// A new file beside the open one: its name, and its path in the vault.
    typealias Copy = (name: String, path: String)

    var load: @MainActor () async -> CodeDisk.Loaded?
    /// Saves `data` over the file if it still is `version`; returns the new version.
    var save: @MainActor (_ data: Data, _ version: String) async throws -> String
    /// Puts `data` in a new file beside this one.
    var copy: @MainActor (_ data: Data) async throws -> Copy
    /// The same file, saved now and on this thread: for the moment the app quits.
    var saveBeforeQuit: (@MainActor (_ data: Data, _ version: String) throws -> String)?
    /// A new file beside this one, also written now: when the app quits and the
    /// file itself was changed by another program.
    var copyBeforeQuit: (@MainActor (_ data: Data) throws -> Copy)?
    /// True when the file is not there any more.
    var isGone: @MainActor () -> Bool = { false }
    /// The io of the file at this vault path: where typing goes on after the
    /// original was deleted, or changed into something that can't be shown.
    var elsewhere: (@MainActor (_ path: String) -> CodeIO)?

    static func vault(_ workspace: Workspace, path: String, url: URL) -> CodeIO {
        let disk = BoardDisk()
        func named(_ copy: SavedBoard) -> Copy { ((copy.path as NSString).lastPathComponent, copy.path) }
        return CodeIO(
            load: { await read(url) },
            save: { data, version in try await disk.apply(.write(path: path, data: data, version: version), in: workspace).version },
            copy: { data in named(try await disk.apply(.writeCopy(path: path, data: data), in: workspace)) },
            saveBeforeQuit: { data, version in try workspace.apply(.write(path: path, data: data, version: version)).version },
            copyBeforeQuit: { data in named(try workspace.apply(.writeCopy(path: path, data: data))) },
            isGone: { var info = stat(); return lstat(url.path, &info) != 0 && errno == ENOENT },
            elsewhere: { vault(workspace, path: $0, url: workspace.vault.url(forRelativePath: $0)) })
    }

    /// Nil also when it is another kind of file by now, such as a drawing: the
    /// Library shows that with another page.
    nonisolated static func read(_ url: URL) async -> CodeDisk.Loaded? {
        await Task.detached {
            guard (try? DocumentRecognizer.recognize(url))?.kind == .code else { return nil }
            return try? CodeDisk.read(url)
        }.value
    }
}

/// The open code file: its text as the page has it, what is on disk, what
/// the check found, and what to tell the person. It does not know the page.
///
/// Two promises. What is typed is always on its way to a file: this one, or a
/// copy beside it when this one is not what it was. And a version another
/// program wrote is never written over. Everything that waits for the disk
/// takes its turn (`inTurn`), so a look at the file never sees a save halfway;
/// only quitting, which has no later, goes past the line (`flushForQuit`).
@MainActor
@Observable
final class CodeFileModel {
    let name: String
    let language: CodeLanguage
    /// One sentence when the file can't be changed here.
    let onlyToLook: String?
    /// Where the file is; nil when it is in no vault.
    @ObservationIgnored var place: CodePlace?
    /// What the person sees at the foot of the page, if anything.
    private(set) var status: String?
    /// What is wrong with the text as it is now; empty until it is checked.
    private(set) var report = CodeReport.none
    /// The last answer of the check. It stays while someone types and the
    /// next check waits, so that nothing on the page comes and goes with each key.
    private(set) var lastReport = CodeReport.none
    private(set) var text: String

    /// How long after the last key the file is saved, and the check run.
    @ObservationIgnored var saveDelay = Duration.milliseconds(700)
    @ObservationIgnored var checkDelay = Duration.milliseconds(250)
    /// How long after a closed page couldn't be saved it is tried again.
    @ObservationIgnored var retryDelay = Duration.seconds(5)
    /// How long a file may be away, or half written, before typing goes on in
    /// a copy: some programs take a file away before they put the new one there.
    @ObservationIgnored var returnDelay = Duration.seconds(1)
    /// The page shows another text: the file changed outside.
    @ObservationIgnored var onAdopt: (String) -> Void = { _ in }
    /// The report is new.
    @ObservationIgnored var onReport: () -> Void = {}
    /// Takes the person to the first problem.
    @ObservationIgnored var onShowProblems: () -> Void = {}
    /// Does what the sentence about the first problem offers.
    @ObservationIgnored var onFix: () -> Void = {}
    /// Typing goes on in the copy at this path in the vault. Whoever shows the
    /// file shows that one from now on.
    @ObservationIgnored var onGoesOn: (String) -> Void = { _ in }
    /// The page has no room under the row of the first problem, because the
    /// line goes on below it: the sentence stands at the foot instead.
    var problemIsInFoot = false
    /// The page hands over what it still holds: letters an input method is
    /// composing, a drop that isn't over. For a moment that has no later.
    @ObservationIgnored var takePage: () -> Void = {}
    /// The page can't show another text just now, for the same reasons. It
    /// calls `pageIsFree` when it can.
    @ObservationIgnored var isPageBusy: () -> Bool = { false }

    /// Whose page the handlers above belong to.
    @ObservationIgnored weak var page: AnyObject?

    /// Nil when the file can only be looked at.
    @ObservationIgnored private var io: CodeIO?
    /// Reads the file; also one that can only be looked at is followed.
    @ObservationIgnored private var load: (@MainActor () async -> CodeDisk.Loaded?)?
    @ObservationIgnored private var version: String
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var line: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let center: NotificationCenter
    /// The copy that holds what is typed, while this file is another program's
    /// and the page doesn't show that yet. One burst of typing makes one copy.
    @ObservationIgnored private var aside: (copy: CodeIO.Copy, version: String)?
    /// What a save under way is writing: the file may already be this.
    @ObservationIgnored private var writingVersion: String?
    /// How often quitting wrote past a save that was under way.
    @ObservationIgnored private var flushes = 0
    /// The file changed while the page was busy.
    @ObservationIgnored private var hasNews = false
    @ObservationIgnored private var couldNotSave = false

    /// `center` is where the app says it is quitting or going to the back.
    init(
        name: String, language: CodeLanguage, loaded: CodeDisk.Loaded, onlyToLook: String?, io: CodeIO?,
        load: (@MainActor () async -> CodeDisk.Loaded?)? = nil, center: NotificationCenter = .default
    ) {
        (self.name, self.language, self.onlyToLook) = (name, language, onlyToLook)
        (text, version) = (loaded.text, loaded.version)
        self.io = onlyToLook == nil ? io : nil
        self.load = load ?? io?.load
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
        takePage()
        guard let io, let quick = io.saveBeforeQuit, !isSafe else { return }
        timer?.cancel()
        flushes += 1
        let data = Data(text.utf8)
        for known in [version, writingVersion].compactMap({ $0 }) {
            if let saved = try? quick(data, known) {
                (version, aside) = (saved, nil)
                return
            }
        }
        if let copy = try? io.copyBeforeQuit?(data) { aside = (copy, Workspace.boardVersion(data)) }
    }

    var isEditable: Bool { io != nil }
    /// The text is not what is on disk yet.
    var isDirty: Bool { textVersion != version }
    var canFormat: Bool { language == .json && isEditable }
    private var textVersion: String { Workspace.boardVersion(Data(text.utf8)) }
    /// What is typed is in a file: this one, or the copy beside it.
    private var isSafe: Bool {
        let mine = textVersion
        return mine == version || mine == aside?.version
    }

    // MARK: - Typing

    /// The page says `new` now.
    func typed(_ new: String) {
        // Byte for byte: Swift calls both spellings of é equal, a file doesn't.
        guard !TextEdit.same(new, text) else { return }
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
        // A last word from a page that is gone doesn't wait.
        if isClosed { return _ = Task { await self.saveNow() } }
        timer = Task { [weak self, saveDelay] in
            guard (try? await Task.sleep(for: saveDelay)) != nil else { return }
            await self?.saveNow()
        }
    }

    /// The page can take another text again.
    func pageIsFree() {
        guard hasNews, !isPageBusy() else { return }
        hasNews = false
        Task { await refresh() }
    }

    // MARK: - Check

    /// `report` is about the text as it is now.
    private(set) var isChecked = false

    private func check() {
        checking?.cancel()
        isChecked = false
        guard language == .json else { return }
        let wait = checkDelay
        checking = Task { [weak self] in
            guard (try? await Task.sleep(for: wait)) != nil else { return }
            await self?.answer()
        }
    }

    /// Runs the check now and waits for it.
    func checkNow() async {
        checking?.cancel()
        guard language == .json else { return }
        await answer()
    }

    /// The answer now, for someone who asked to see the problems.
    func checkAtOnce() {
        guard !isChecked, language == .json else { return }
        checking?.cancel()
        let found = CodeReport.check(text, language: language, fileName: name)
        (report, lastReport, isChecked) = (found, found, true)
        onReport()
    }

    private func answer() async {
        let (current, language, name, mine) = (text, language, name, generation)
        let found = await Task.detached(priority: .userInitiated) { CodeReport.check(current, language: language, fileName: name) }.value
        // An answer about an older text says nothing about this one.
        guard mine == generation else { return }
        (report, lastReport, isChecked) = (found, found, true)
        onReport()
    }

    // MARK: - Save

    /// Everything that reads or writes the file, one after another.
    private func inTurn<Answer: Sendable>(_ work: @escaping @MainActor () async -> Answer) async -> Answer {
        let previous = line
        let task = Task {
            await previous?.value
            return await work()
        }
        line = Task { _ = await task.value }
        return await task.value
    }

    /// Saves what is typed. A text that is the file's own bytes writes nothing.
    func saveNow() async {
        timer?.cancel()
        await inTurn { await self.write() }
    }

    private func write() async {
        guard let io else { return }
        guard !isSafe else {
            // Undone, perhaps, after a save that failed: nothing is unsaved now.
            if couldNotSave { (couldNotSave, status) = (false, nil) }
            return
        }
        let data = Data(text.utf8), flushed = flushes
        writingVersion = Workspace.boardVersion(data)
        defer { writingVersion = nil }
        do {
            let saved = try await io.save(data, version)
            // Quitting has put a newer text there since.
            guard flushed == flushes else { return }
            (version, aside) = (saved, nil)
            if couldNotSave { (couldNotSave, status) = (false, nil) }
        } catch WorkspaceError.changedSince, WorkspaceError.noSuchDocument {
            guard flushed == flushes else { return }
            await keepAside()
        } catch {
            (couldNotSave, status) = (true, "Context couldn’t save this file. What you typed is still here.")
        }
    }

    /// The file is not what it was when it was read, so what was typed goes in
    /// a file of its own, and the page shows what is on disk. Nothing is lost.
    /// When the file is gone, or became something that can't be shown, typing
    /// goes on in the new file.
    private func keepAside() async {
        guard let io else { return }
        var hasWaited = false
        while true {
            guard await putAside(Data(text.utf8), io), let aside else {
                (couldNotSave, status) = (true, "Another program changed this file, and Context couldn’t keep your version. It is still here, unsaved.")
                return
            }
            let now = await io.load()
            // Typing went on meanwhile, and goes along before the page changes.
            guard aside.version == textVersion else { continue }
            if now == nil, !hasWaited {
                hasWaited = true
                try? await Task.sleep(for: returnDelay)
                continue
            }
            couldNotSave = false
            guard let now else {
                status = io.isGone()
                    ? "This file was deleted or moved. Your text is saved as “\(aside.copy.name)”, and typing goes on there."
                    : "This file changed outside Context into something that can’t be shown here. Your text is saved as “\(aside.copy.name)”, and typing goes on there."
                guard let elsewhere = io.elsewhere?(aside.copy.path) else { return }
                (self.io, load, version, self.aside) = (elsewhere, elsewhere.load, aside.version, nil)
                if !isClosed { onGoesOn(aside.copy.path) }
                return
            }
            status = "This file changed outside Context. Your version is saved as “\(aside.copy.name)”."
            if isPageBusy() { hasNews = true } else { adopt(now) }
            return
        }
    }

    /// Puts `data` in the copy beside this file, or makes one.
    private func putAside(_ data: Data, _ io: CodeIO) async -> Bool {
        let mine = Workspace.boardVersion(data)
        if let aside {
            if aside.version == mine { return true }
            if let same = io.elsewhere?(aside.copy.path), let saved = try? await same.save(data, aside.version) {
                self.aside = (aside.copy, saved)
                return true
            }
        }
        guard let copy = try? await io.copy(data) else { return false }
        aside = (copy, mine)
        return true
    }

    private func adopt(_ loaded: CodeDisk.Loaded) {
        (version, aside) = (loaded.version, nil)
        guard !TextEdit.same(loaded.text, text) else { return }
        text = loaded.text
        generation += 1
        report = .none
        onAdopt(loaded.text)
        check()
    }

    /// The file may have changed: the host saw it. What this model saved
    /// itself is not news, and a change under unsaved typing is kept aside.
    /// False when this page can't show the file any more.
    @discardableResult
    func refresh() async -> Bool {
        guard !isClosed else { return true }
        return await inTurn { await self.follow() }
    }

    /// The file is gone or another kind, so the page may go. What is typed is
    /// put in a file now, if it wasn't yet. False when no file takes it.
    func settle() async -> Bool {
        takePage()
        await saveNow()
        return hasNothingUnsaved
    }

    private var hasNothingUnsaved: Bool { io == nil || isSafe }

    private func follow() async -> Bool {
        guard !isClosed, let load else { return true }
        var now = await load()
        if now == nil, hasNothingUnsaved {
            // It may be half written.
            try? await Task.sleep(for: returnDelay)
            now = await load()
        }
        guard let now else {
            if hasNothingUnsaved { return false }
            // What is typed goes on in a copy, and doesn't wait for the timer.
            await write()
            return true
        }
        guard now.version != version else { return true }
        if isPageBusy() { hasNews = true } else if io != nil, isDirty { await keepAside() } else { adopt(now) }
        return true
    }

    /// The page goes away. What it holds is saved, beside the file if the file
    /// won't take it; and when nothing takes it, it is tried again until
    /// something does, or until Context quits.
    func close() async {
        takePage()
        isClosed = true
        checking?.cancel()
        await saveNow()
        if await isKept() { return letGo() }
        Task {
            while true {
                try? await Task.sleep(for: retryDelay)
                await saveNow()
                if await isKept() { return letGo() }
            }
        }
    }

    private func isKept() async -> Bool {
        guard io != nil, !isSafe else { return true }
        await inTurn { if let io = self.io, !self.isSafe { _ = await self.putAside(Data(self.text.utf8), io) } }
        return isSafe
    }

    /// Only now: quitting while the last save is under way must still be heard.
    private func letGo() {
        observers.forEach(center.removeObserver)
        observers = []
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
            io: workspace.flatMap { workspace in path.map { CodeIO.vault(workspace, path: $0, url: file.url) } },
            load: { [url = file.url] in await CodeIO.read(url) })
        model.onGoesOn = host.follower()
        if path != nil { model.place = workspace.map { CodePlace(vault: $0.vault, file: file.url) } }
        return pane(model)
    }

    static func pane(_ model: CodeFileModel) -> FilePane {
        FilePane(
            view: AnyView(CodeFileView(model: model)),
            refresh: { await model.refresh() },
            settle: { await model.settle() },
            close: { await model.close() })
    }
}

struct CodeFileView: View {
    let model: CodeFileModel

    var body: some View {
        VStack(spacing: 0) {
            FileTitle(name: model.name)
            CodeTextHost(model: model)
            if model.status != nil || model.lastReport.sentence != nil { foot }
        }
    }

    /// In line with the text: what happened to the file, and what the check found.
    private var foot: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let status = model.status {
                Text(status).accessibilityIdentifier("library.code.status")
            }
            if model.problemIsInFoot, let error = model.lastReport.error {
                ProblemRow.Line(message: error.message, fix: model.isEditable && error.fix != nil ? { model.onFix() } : nil)
                    .frame(height: CodeLook.scaled(30))
                    .help(error.message)
            }
            if let found = model.lastReport.sentence {
                Button { model.onShowProblems() } label: { Text(found).lineLimit(1).truncationMode(.tail) }
                    .buttonStyle(.plain)
                    .help("Show the problems (F8)")
                    .accessibilityHint("Shows the problems")
                    .accessibilityIdentifier("library.code.problems")
            }
        }
        // With the button it would touch the text above it and the window's edge.
        .padding(.top, model.problemIsInFoot ? 10 : 0)
        .padding(.bottom, model.problemIsInFoot ? 14 : 0)
        .font(.system(size: 14))
        .foregroundStyle(Color.ctx(.secondary))
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .padding(.leading, LineRuler.thickness(lines: 1) + CodeLook.sideInset)
        .padding(.trailing, 24)
    }
}
