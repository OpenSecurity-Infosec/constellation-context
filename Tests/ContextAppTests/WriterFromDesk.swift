import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDocuments
import ContextDomain
import ContextIndex
import ContextMeter
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// A page on the overlay in a vault with other notes, a real index over them,
/// the writer with a fake model, and settings and choices in memory. The page
/// is `Scratch/Now.md`.
@MainActor
final class WriterFromDesk {
    let desk: Desk
    let tv: ContextTextView
    let writer: WriterExtension
    let environment: WriterEnvironment
    let transport = WriterTransport()
    let settings = SettingsBox()
    let ledger = WriterLedger(file: nil)
    let choices = WriterChoices(file: nil)
    let index: AppIndex
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-from-\(UUID().uuidString)", isDirectory: true)
    let outcomes = WriterDesk.OutcomeBox()
    var from: WriterFrom { writer.from }

    init(
        _ text: String, _ files: [String: String], models: [String] = ["muse-ember-1.1"], size: NSSize? = nil, hiddenList: HiddenList = .standard,
        below: [EditorExtension] = [], after: [EditorExtension] = [], before prepare: (WriterFromDesk.Early) throws -> Void = { _ in }
    ) async throws {
        desk = try Desk(text, named: "Now", hiddenList: hiddenList)
        let root = desk.vault.root
        for (path, text) in files { try SampleFiles.write(Data(text.utf8), path, in: root) }
        settings.value.writing.models = models
        try prepare(Early(vault: desk.vault, ledger: ledger, settings: settings, choices: choices, transport: transport))
        let index = AppIndex(databaseURL: folder.appendingPathComponent("support/index.sqlite"), registry: .standard)
        self.index = index
        index.start(vaultRoot: root)
        // For the tables, when a test puts them on the page.
        NoteTableSource.connect(desk.controller, index)
        if let size { desk.controller.window.setFrame(NSRect(origin: NSPoint(x: 60, y: 60), size: size), display: true) }
        tv = try desk.overlayView()
        let transport = transport, settings = settings, box = outcomes, vault = desk.vault
        environment = WriterEnvironment(
            settings: { settings.value }, hasKey: { true },
            baseClient: { ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "base"), apiKey: "k", transport: transport) },
            markOutcome: { box.items.append(($0, $1)) }, clock: QuickClock(), privacy: { WriterExtension.privacy(for: $0) },
            places: { view in
                guard let editor = view.heldPage?.openEditor, let note = editor.note, let url = editor.notes.url(of: note), let path = vault.relativePath(of: url) else { return nil }
                return WriterPlaces(vault: vault, path: path, reader: index.reader)
            },
            ledger: ledger, choices: choices)
        writer = WriterExtension(environment)
        try await until("the index") { (try? await index.find("", inProject: nil).notice) == .some(nil) }
        writer.from.pause = .milliseconds(1)
        // The window comes with every feature. What those drew goes with them,
        // and the ones put here are told what is on the page.
        for layer in tv.subviews where layer is PageLayer { layer.removeFromSuperview() }
        tv.install(below + [writer] + after, scroll: try #require(tv.enclosingScrollView))
        tv.refreshStyling()
        writer.from.indexChanged()
        try await until("the first choice") { self.isChosen }
    }

    struct Early {
        var vault: BaseVault
        var ledger: WriterLedger
        var settings: SettingsBox
        var choices: WriterChoices
        var transport: WriterTransport
    }

    var isChosen: Bool { !from.isLooking && from.rounds > 0 }
    var picked: [String] { from.plan.picks.map(\.title) }
    var leftOut: [String: String] { Dictionary(from.plan.leftOut.map { ($0.title, $0.why) }, uniquingKeysWith: { first, _ in first }) }
    var shown: String? { writer.suggester?.shown?.text }

    func end() {
        writer.suggester?.close()
        index.closeForQuit(waitingAtMost: .seconds(30))
        desk.close()
        try? FileManager.default.removeItem(at: folder)
    }

    func until(_ what: String, _ condition: () async -> Bool) async throws {
        if await waitInTurns(what, pump: { desk.pump(0.002) }, condition) { return }
        Issue.record("Waited too long: \(what)")
        throw CancellationError()
    }

    /// Every model has answered: only its time limit is still counted.
    func free() async throws {
        let most = settings.value.writing.askOthers == .everyTime ? settings.value.writing.models.count : 1
        try await until("the models to be free") { (self.writer.suggester?.unfinishedTasks ?? 0) <= most }
    }

    /// Asks by hand and gives back the request that left.
    @discardableResult
    func ask() async throws -> (system: String, page: String, body: String) {
        try await free()
        let before = transport.bodies.count
        tv.keyDown(with: key(42, "\\", flags: .option))
        try await until("a request") { self.transport.bodies.count > before && self.from.sent != nil }
        desk.pump(0.02)
        await Task.yield()
        return try Self.read(#require(transport.bodies.last))
    }

    /// The same note in the Library's window, with a writer of its own.
    func inLibrary() async throws -> (page: ContextTextView, writer: WriterExtension) {
        let page = try desk.libraryView(), other = WriterExtension(environment)
        other.from.pause = .milliseconds(1)
        for layer in page.subviews where layer is PageLayer { layer.removeFromSuperview() }
        page.install([other], scroll: try #require(page.enclosingScrollView))
        page.refreshStyling()
        try await until("the choice in the Library") { other.from.rounds > 0 && !other.from.isLooking }
        return (page, other)
    }

    /// Until the index has a note under this name in this place.
    func untilIndexed(_ path: String, _ value: (key: String, value: String)? = nil) async throws {
        let reader = try #require(index.reader)
        let query = NoteRowQuery(filter: value.map { .test(key: $0.key, op: .equals, value: $0.value) }, columns: ["file.name"], limit: 500, scanLimit: NoteRowQuery.mostScanned)
        try await until("\(path) in the index") { (try? await reader.rows(query, includePrivate: true))?.rows.contains { $0.path == path } == true }
    }

    static func read(_ body: String) throws -> (system: String, page: String, body: String) {
        let json = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: Any]])
        func text(_ role: String) -> String { messages.first { $0["role"] as? String == role }?["content"] as? String ?? "" }
        return (text("system"), text("user"), body)
    }

    func key(_ code: UInt16, _ characters: String = "", flags: NSEvent.ModifierFlags = [], in tv: ContextTextView? = nil) -> NSEvent {
        let tv = tv ?? self.tv
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: tv.window?.windowNumber ?? 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)!
    }

    func escape() { tv.keyDown(with: key(53, "\u{1B}")) }
}

/// Running text with words in it that nobody else has.
func writerProse(_ word: String, _ count: Int = 200) -> String {
    stride(from: 0, to: count, by: 10).map { "The \(word)\($0) held up well and we wrote it down." }.joined(separator: " ")
}
