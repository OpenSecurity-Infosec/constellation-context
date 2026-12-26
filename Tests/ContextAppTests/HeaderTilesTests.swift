import AppKit
@testable import ContextApp
import ContextAI
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// The header at rest draws nothing, revealed it draws the tiles and (off
/// Scratch) the pad name; "What the AI gets" shows what the guard yields;
/// Share hands the typed text to the picker. Test windows are quiet and put
/// away; nothing opens the real share picker or a popover.
@MainActor
@Suite(.serialized) struct HeaderTilesTests {
    func pump(_ s: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    func makeController(width: CGFloat = 720) -> ContextWindowController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-tiles-\(UUID().uuidString)", isDirectory: true)
        let controller = ContextWindowController(workspace: Workspace(vault: BaseVault(root: root)), live: false)
        controller.window.setFrame(NSRect(x: 80, y: 80, width: width, height: 480), display: true)
        controller.window.makeKeyAndOrderFront(nil)
        pump(0.3)
        return controller
    }

    /// The window drawn to pixels, as `SnapshotTests.snap` does.
    func render(_ window: NSWindow) throws -> NSBitmapImageRep {
        pump(0.4)
        let view = try #require(window.contentView?.superview ?? window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// How many pixels in the header row, from `fromX` to the right edge, differ from the page.
    func inked(_ rep: NSBitmapImageRep, from fromX: Int, to toX: Int? = nil, background: NSColor) -> Int {
        let bg = background.usingColorSpace(.deviceRGB) ?? background
        var count = 0
        let rows = Int(ZenMetrics.headerHeight * CGFloat(rep.pixelsHigh) / CGFloat(rep.size.height))
        let scale = Double(rep.pixelsWide) / Double(rep.size.width)
        // The window's own 1 point line runs along the top and the right edge, and curves at the corners.
        let edge = Int((2 * scale).rounded(.up))
        for y in edge..<rows {
            for x in Int(Double(fromX) * scale)..<min(rep.pixelsWide - edge, Int(Double(toX ?? Int(rep.size.width) - 14) * scale)) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let off = abs(c.redComponent - bg.redComponent) + abs(c.greenComponent - bg.greenComponent) + abs(c.blueComponent - bg.blueComponent)
                if off > 0.02 { count += 1 }
            }
        }
        return count
    }

    /// The page colour as drawn: a pixel low in the window, away from text.
    func page(_ rep: NSBitmapImageRep) -> NSColor {
        rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh - 40) ?? .clear
    }

    /// Where the three tiles begin: 18 from the right edge, 34 wide, 6 apart.
    func tilesFrom(_ width: CGFloat) -> Int { Int(width - 18 - 3 * 34 - 2 * 6) }

    /// Right of the traffic lights.
    let afterLights = 76

    @Test(arguments: [false, true]) func atRestTheHeaderIsBlank(dark: Bool) throws {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        controller.chrome.pointer(nil, height: 480)
        let scratch = try render(window)
        #expect(inked(scratch, from: afterLights, background: page(scratch)) == 0, "Scratch header is blank at rest")

        _ = try controller.workspace.apply(.createProject(name: "Larkspur"))
        controller.switchPad(.project("Larkspur"))
        controller.chrome.pointer(nil, height: 480)
        let project = try render(window)
        #expect(inked(project, from: afterLights, background: page(project)) == 0, "a project header is blank at rest")
    }

    @Test func revealedTheTilesAreDrawnAndScratchHasNoName() throws {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 480)
        let rep = try render(window)
        let tilesFrom = tilesFrom(720)
        #expect(inked(rep, from: tilesFrom, background: page(rep)) > 200, "the tiles are drawn")
        #expect(inked(rep, from: afterLights, to: tilesFrom - 4, background: page(rep)) == 0, "no pad name on Scratch")
    }

    @Test func aProjectShowsItsNameCentred() throws {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        _ = try controller.workspace.apply(.createProject(name: "Larkspur"))
        controller.switchPad(.project("Larkspur"))
        controller.chrome.pointer(CGPoint(x: 300, y: 10), height: 480)
        let rep = try render(window)
        let tilesFrom = tilesFrom(720)
        #expect(inked(rep, from: 300, to: 420, background: page(rep)) > 20, "the name is drawn in the middle")
        #expect(inked(rep, from: afterLights, to: 250, background: page(rep)) == 0)
        #expect(inked(rep, from: 470, to: tilesFrom - 4, background: page(rep)) == 0)
    }

    @Test func aLongProjectNameFitsAtMinimumWidth() throws {
        let controller = makeController(width: 360)
        let window = controller.window
        defer { window.orderOut(nil) }
        let name = String(repeating: "Larkspur", count: 5)
        _ = try controller.workspace.apply(.createProject(name: name))
        controller.switchPad(.project(name))
        controller.chrome.pointer(CGPoint(x: 180, y: 10), height: 480)
        let rep = try render(window)
        let tilesFrom = tilesFrom(360)
        #expect(inked(rep, from: afterLights, to: tilesFrom - 4, background: page(rep)) > 0)
        #expect(inked(rep, from: afterLights, to: 140, background: page(rep)) == 0, "the name keeps off the lights")
        #expect(inked(rep, from: tilesFrom - 3, to: tilesFrom, background: page(rep)) == 0, "and off the tiles")
    }

    // MARK: What the AI gets

    @Test func theEyeShowsWhatTheGuardYields() throws {
        let text = "Plan the offsite\npassword: hunter2-correct-horse\nbook the room"
        let gets = AIGets(text: text, textGuard: ContextWindowController.textGuard(BaseVault(root: FileManager.default.temporaryDirectory.appendingPathComponent("ctx-guard-\(UUID().uuidString)", isDirectory: true))))
        #expect(gets.text == BlackOut.cover(text).text)
        #expect(gets.tokens == (BlackOut.cover(text).text.count + 3) / 4)
    }

    @Test func aPrivateNoteGivesNoText() {
        let gets = AIGets(text: "secret plans #private", textGuard: ContextWindowController.textGuard(BaseVault(root: FileManager.default.temporaryDirectory.appendingPathComponent("ctx-guard-\(UUID().uuidString)", isDirectory: true))))
        #expect(gets.content == .isPrivate)
        #expect(gets.text == nil)
        #expect(gets.tokens == 0)
    }

    @Test func menuItemOpensThePopoverWithTheTypedText() async throws {
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        controller.appendToCurrent("Typed just now")
        #expect(controller.chrome.aiGets == nil)
        let item = try #require(controller.noteMenuItems(for: .menuBar).first { $0.accessibilityIdentifier() == "note.aiGets" })
        #expect(item.keyEquivalent == "i" && item.keyEquivalentModifierMask == [.command, .option])
        #expect(item.target != nil && item.action != nil)
        // The popover itself closes when another suite's window takes over.
        #expect(await controller.showAIGets().value?.text == "Typed just now")
        controller.chrome.aiGets = nil
    }

    /// Another program marked the file private, or its companion does: the
    /// typed text alone wouldn't say so.
    @Test(arguments: [true, false]) func aMarkOnDiskGivesNoText(companion: Bool) async throws {
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        controller.appendToCurrent("Harbour plans")
        controller.flushNow()
        let file = try #require(controller.store.fileURL(id: controller.noteID))
        if companion {
            try "---\nsource: \(file.lastPathComponent)\nprivate: true\n---\n".write(to: file.appendingPathExtension("md"), atomically: true, encoding: .utf8)
        } else {
            try "---\nprivate: true\n---\nHarbour plans\n".write(to: file, atomically: true, encoding: .utf8)
        }
        let gets = try #require(await controller.showAIGets().value)
        #expect(gets.content == .heldBack || gets.content == .isPrivate)
        #expect(gets.text == nil)
        controller.chrome.aiGets = nil
    }

    // MARK: Share

    @Test func shareHandsTheNoteTextToThePicker() throws {
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        controller.appendToCurrent("Share me\n- plain *Markdown*")
        var shared: [String] = []
        controller.sharePresenter = { text, _, _ in shared.append(text) }
        controller.shareNote()
        #expect(shared == ["Share me\n- plain *Markdown*"])
        let item = try #require(controller.noteMenuItems(for: .menuBar).first { $0.accessibilityIdentifier() == "note.share" })
        #expect(item.title == "Share…")
    }

    /// The plus and find tiles are gone; the same actions stay in the more menu and on their keys.
    @Test func newNoteAndFindAreInTheMoreMenuAndOnTheirKeys() throws {
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        for place in [ContextWindowController.NoteMenuPlace.more, .menuBar] {
            let items = controller.noteMenuItems(for: place)
            let new = try #require(items.first { $0.accessibilityIdentifier() == "note.new" })
            let find = try #require(items.first { $0.accessibilityIdentifier() == "note.search" })
            #expect(new.title == "New Note" && new.keyEquivalent == "n" && new.keyEquivalentModifierMask == .command)
            #expect(find.title == "Find…" && find.keyEquivalent == "k" && find.keyEquivalentModifierMask == .command)
        }
    }

    @Test func tilesAreTheDesignsSize() {
        #expect(HeaderTileLook.size == CGSize(width: 34, height: 34))
        #expect(HeaderTileLook.spacing == 6)
        #expect(ZenMetrics.headerHeight == 52, "tiles start 18 from the top and are 34 high")
    }

    @Test func moreMenuHasPadsAndTheOthersDoNot() throws {
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        _ = try controller.workspace.apply(.createProject(name: "Larkspur"))
        let more = controller.noteMenuItems(for: .more).first { $0.title == "Pads" }
        let titles = more?.submenu?.items.map(\.title) ?? []
        #expect(titles.contains("Scratch  ⌘1"))
        #expect(titles.contains("New Project…"))
        #expect(titles.contains { $0.hasPrefix("Larkspur") })
        #expect(controller.noteMenuItems(for: .canvas).allSatisfy { $0.title != "Pads" })
    }

    @Test func tilesAreInTheAccessibilityTreeWhileHidden() throws {
        _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer { _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false)) }
        let controller = makeController()
        defer { controller.window.orderOut(nil) }
        pump(0.5)
        var ids = Set<String>()
        var seen = Set<ObjectIdentifier>()
        func collect(_ object: Any, depth: Int) {
            guard depth < 24, let obj = object as? NSObject, seen.insert(ObjectIdentifier(obj)).inserted else { return }
            let idSel = NSSelectorFromString("accessibilityIdentifier")
            if obj.responds(to: idSel), let id = obj.perform(idSel)?.takeUnretainedValue() as? String, !id.isEmpty { ids.insert(id) }
            let kids = NSSelectorFromString("accessibilityChildren")
            if obj.responds(to: kids), let list = obj.perform(kids)?.takeUnretainedValue() as? [Any] { list.forEach { collect($0, depth: depth + 1) } }
            (obj as? NSView)?.subviews.forEach { collect($0, depth: depth + 1) }
        }
        if let hosting = controller.window.contentView?.subviews.first { collect(hosting, depth: 0) }
        for id in ["overlay.padMenu", "overlay.aiReads", "overlay.share", "overlay.more"] {
            #expect(ids.contains(id), "\(id) missing: \(ids)")
        }
        #expect(!ids.contains("overlay.newNote") && !ids.contains("overlay.search"), "no plus or find tile: \(ids)")
    }

    // MARK: Fresh open

    /// Opening the overlay anew leaves the page at the very top, whatever the note's length,
    /// so the title is not in the fade.
    @Test(arguments: [3, 80]) func freshOpenIsScrolledToTheTop(lines: Int) throws {
        let controller = makeController()
        let window = controller.window
        defer { window.orderOut(nil) }
        controller.appendToCurrent((["Title of the note"] + (1..<lines).map { "line number \($0)" }).joined(separator: "\n"))
        controller.render()
        pump(0.3)
        controller.toggle()
        #expect(!window.isVisible)
        controller.toggle()
        pump(0.5)
        // Opening finishes on later turns of the run loop; a loaded Mac needs
        // more than half a second. Wait for the page to stop moving, not for
        // a particular answer.
        var last = "", steady = 0
        let end = ContinuousClock.now + .seconds(60)
        while steady < 3, ContinuousClock.now < end {
            pump(0.2)
            let now = ContextTextView.active.map { "\($0.window === window) \($0.selectedRange()) \($0.enclosingScrollView?.contentView.bounds.origin.y ?? 0)" } ?? ""
            steady = now == last ? steady + 1 : 0
            last = now
        }
        let tv = try #require(ContextTextView.active)
        let scroll = try #require(tv.enclosingScrollView)
        #expect(tv.selectedRange().location == 0, "caret at the first line")
        #expect(scroll.contentView.bounds.origin.y <= 0.5, "scrolled to the top, got \(scroll.contentView.bounds.origin.y)")
        let title = tv.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
        let inView = tv.convert(window.convertFromScreen(title), from: nil)
        #expect(inView.minY - tv.visibleRect.minY >= ZenMetrics.headerFade - 1, "the title clears the fade")
    }
}
