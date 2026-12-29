import AppKit
import ContextDomain
@testable import ContextApp
@testable import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// Time that passes only when a test says so.
@MainActor
final class FakeTime {
    private final class Now: @unchecked Sendable { var date = Date() }
    private let now = Now()
    private var work: [(id: UUID, due: Date, body: @MainActor () -> Void)] = []

    var clock: @Sendable () -> Date { { [now] in now.date } }

    var timing: Timing {
        Timing(now: clock) { [weak self] delay, body in
            let id = UUID()
            if let self { work.append((id, now.date.addingTimeInterval(delay), body)) }
            return { self?.work.removeAll { $0.id == id } }
        }
    }

    /// Runs what falls due on the way, in order.
    func pass(_ seconds: TimeInterval) {
        let end = now.date.addingTimeInterval(seconds)
        while let next = work.filter({ $0.due <= end }).min(by: { $0.due < $1.due }) {
            work.removeAll { $0.id == next.id }
            now.date = max(now.date, next.due)
            next.body()
        }
        now.date = end
    }
}

/// The real overlay and the real Library editor on one note in a temp vault.
@MainActor
final class Desk {
    let vault: BaseVault
    let workspace: Workspace
    let controller: ContextWindowController
    let note: UUID
    var url: URL
    private var libraryWindow: NSWindow?
    private(set) var model: LibraryModel!
    private var turns = 0
    let time = FakeTime()

    init(_ text: String, named name: String = "Sample", index: AppIndex? = nil, hiddenList: HiddenList = .standard) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-open-\(UUID().uuidString)", isDirectory: true)
        vault = BaseVault(root: root, hiddenList: hiddenList)
        workspace = Workspace(vault: vault)
        guard case .note(let id) = try workspace.apply(.createNote(.scratch, text: text)) else { throw WorkspaceError.noSuchNote }
        try workspace.apply(.renameNote(.scratch, id: id, name: name))
        note = id
        url = vault.scratch.appendingPathComponent(name + ".md")
        controller = ContextWindowController(workspace: workspace, live: false, index: index)
        controller.libraryRegistry = LinkedVaultRegistry(fileURL: vault.state.appendingPathComponent("vaults.json"))
        controller.openNotes.timing = time.timing
        useTime(in: .scratch)
    }

    func useTime(in pad: Pad) { workspace.store(for: pad).now = time.clock }

    func close() {
        libraryWindow?.orderOut(nil)
        libraryWindow?.contentView = nil
        controller.window.orderOut(nil)
        try? FileManager.default.removeItem(at: vault.root)
    }

    func pump(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    func file() throws -> String { try String(contentsOf: url, encoding: .utf8) }

    /// Another program saves the note.
    func saveOutside(_ text: String, to other: URL? = nil) throws {
        try Data(text.utf8).write(to: other ?? url, options: .atomic)
    }

    func overlayView() throws -> ContextTextView {
        controller.window.orderFront(nil)
        return try mounted(in: controller.window)
    }

    func libraryView(_ id: LibraryItemID? = nil) throws -> ContextTextView {
        let model = makeModel()
        self.model = model
        model.selection = id ?? .note(.scratch, note)
        model.editing = true
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 700, height: 460), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: LibraryView(model: model))
        window.orderFront(nil)
        libraryWindow = window
        model.editor.window = window
        return try mounted(in: window)
    }

    func makeModel() -> LibraryModel {
        LibraryModel(workspace: { [workspace] in workspace }, registry: controller.libraryRegistry, notes: controller.openNotes)
    }

    private func mounted(in window: NSWindow) throws -> ContextTextView {
        func find(_ view: NSView) -> ContextTextView? {
            (view as? ContextTextView) ?? view.subviews.lazy.compactMap(find).first
        }
        let end = ContinuousClock.now + .seconds(600)
        while ContinuousClock.now < end {
            if let tv = window.contentView.flatMap(find) {
                window.makeFirstResponder(tv)
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
                return tv
            }
            pump(0.02)
        }
        throw WorkspaceError.noSuchNote
    }

    /// Real key-downs, straight through without a pause.
    func type(_ text: String, into tv: ContextTextView) {
        guard let window = tv.window else { return }
        for character in text.map(String.init) {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0
            ) else { continue }
            tv.keyDown(with: event)
        }
    }

    /// An AI suggests an edit to the note as it is on disk; it waits.
    func suggest(find: String, replace: String, in path: String? = nil) throws -> String {
        turns += 1
        let turn = "t-\(turns)"
        let path = try path ?? #require(vault.relativePath(of: url))
        let data = try Data(contentsOf: vault.url(forRelativePath: path))
        try workspace.apply(.agent(.edit(AgentEditRequest(
            path: path, base: NoteVersion.of(data), changes: [.init(find: find, replace: replace)],
            turn: turn, agent: "sample-agent"
        ), saving: .hold)))
        return turn
    }

    @discardableResult
    func keepAIEdit(find: String, replace: String) throws -> String {
        let turn = try suggest(find: find, replace: replace)
        try workspace.apply(.turn(.keep(turn: turn)))
        return turn
    }
}

// MARK: - Held edits

extension Desk {
    /// An AI asks for changes to a note as it is on disk.
    func ask(_ turn: String, agent: String = "sample-agent", in path: String? = nil, _ changes: [(find: String, replace: String)], saving: AgentEditSaving = .hold, notify: Bool = true) throws {
        let path = try path ?? #require(vault.relativePath(of: url))
        let data = try Data(contentsOf: vault.url(forRelativePath: path))
        try workspace.apply(.agent(.edit(AgentEditRequest(
            path: path, base: NoteVersion.of(data), changes: changes.map { .init(find: $0.find, replace: $0.replace) }, turn: turn, agent: agent
        ), saving: saving)))
        if notify { controller.openNotes.held.hear([".context/turns/\(turn).json"]) }
    }

    /// Until every page shows what the turns on disk say.
    func settleHeld() async {
        let held = controller.openNotes.held
        func pages() -> [HeldPage] { controller.openNotes.editors.map(\.held) }
        let end = ContinuousClock.now + .seconds(600)
        repeat {
            pump(0.002)
            // What comes back from another thread needs the main actor.
            try? await Task.sleep(for: .milliseconds(2))
            if pages().contains(where: \.waitsForPause) { time.pass(0.3) }
        } while (held.isReading || pages().contains(where: \.isLooking)) && ContinuousClock.now < end
        pump(0.01)
    }
}

/// Waits until `condition` holds, a turn at a time. Hundreds of tests share
/// the main thread, and on a busy Mac one turn can take many seconds, so time
/// alone doesn't say that something hangs: it gives up after two minutes and
/// 2,000 turns, whichever comes last.
@MainActor
func waitInTurns(_ what: String, pump: () -> Void, _ condition: () async -> Bool) async -> Bool {
    let start = ContinuousClock.now
    var turns = 0, isLate = false
    while !(await condition()) {
        let waited = ContinuousClock.now - start
        if waited > .seconds(120) {
            if !isLate { print("LATE WAIT \(what): \(turns) turns in \(waited)") }
            isLate = true
            if turns >= 2_000 || waited > .seconds(1_500) { return false }
        }
        pump()
        try? await Task.sleep(for: .milliseconds(2))
        turns += 1
    }
    if isLate { print("LATE WAIT \(what) ended well: \(turns) turns in \(ContinuousClock.now - start)") }
    return true
}

/// Seconds this thread worked on `body`. What else runs on a busy Mac isn't
/// counted, as it is by a clock.
func worked(_ body: () throws -> Void) rethrows -> Double {
    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    try body()
    return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
}
