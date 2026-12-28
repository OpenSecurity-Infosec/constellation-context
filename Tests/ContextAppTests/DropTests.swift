import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// A drag without a mouse, on a pasteboard of its own.
@MainActor
final class FakeDrag: NSObject, NSDraggingInfo {
    let board = NSPasteboard(name: NSPasteboard.Name("ctx-drop-\(UUID().uuidString)"))
    private static var count = 9_000
    let draggingSequenceNumber: Int
    var draggingSourceOperationMask: NSDragOperation = [.copy, .generic]
    var draggingLocation = NSPoint.zero
    var draggingSource: Any?
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var draggingDestinationWindow: NSWindow? { nil }
    var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    override init() {
        Self.count += 1
        draggingSequenceNumber = Self.count
        super.init()
        board.clearContents()
    }

    convenience init(file: URL) {
        self.init()
        board.writeObjects([file as NSURL])
    }

    convenience init(text: String) {
        self.init()
        board.setString(text, forType: .string)
    }

    func end() { board.releaseGlobally() }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}

/// What was read in the photo, and what the model says about it.
enum DropSample {
    static let lines = [
        ("walkthrough notes", PhotoSpot(x: 60, y: 30, width: 420, height: 50)),
        ("Shared password on the lab printer", PhotoSpot(x: 70, y: 110, width: 560, height: 46)),
        ("Door code on a sticky note", PhotoSpot(x: 70, y: 180, width: 480, height: 46)),
        ("Guest network named “guest-old”", PhotoSpot(x: 70, y: 250, width: 520, height: 46)),
    ]
    static let severities = ["Medium", "High", "Low"]

    static func answer(_ severities: [String] = severities) -> String {
        let rows = severities.enumerated().map { ["lines": [$0.offset + 2], "name": lines[$0.offset + 1].0, "values": ["severity": $0.element, "status": "Open"]] as [String: Any] }
        return String(decoding: (try? JSONSerialization.data(withJSONObject: ["rows": rows])) ?? Data(), as: UTF8.self)
    }

    /// The photo itself: lines of handwriting on paper.
    @MainActor static func photo(_ lines: [(String, PhotoSpot)] = lines, size: NSSize = NSSize(width: 720, height: 340), text: CGFloat = 32) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(red: 0.95, green: 0.93, blue: 0.86, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        for (words, spot) in lines {
            let font = NSFont(name: "Bradley Hand Bold", size: text) ?? NSFont(name: "Noteworthy-Light", size: text * 0.9) ?? .systemFont(ofSize: text * 0.9)
            words.draw(at: NSPoint(x: CGFloat(spot.x), y: size.height - CGFloat(spot.y + spot.height)), withAttributes: [.font: font, .foregroundColor: NSColor(red: 0.16, green: 0.2, blue: 0.36, alpha: 1)])
        }
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }
}

/// The findings of a project on the page, a photo outside the vault, a fake
/// recognizer and a fake model.
@MainActor
final class DropDesk {
    let table: TableDesk
    let tv: ContextTextView
    let ext: DropExtension
    let transport = WriterTransport()
    let photo: URL
    var hasKey = true, canRead = true, isOptionDown = false
    var controller: ContextWindowController { table.controller }

    init(_ text: String = TableDesk.page, note: String = TableDesk.note, size: NSSize? = nil, _ prepare: (TableDesk) throws -> Void = { _ in }) async throws {
        table = try TableDesk()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-photo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        photo = folder.appendingPathComponent("walkthrough.png")
        try DropSample.photo().write(to: photo)
        if text != TableDesk.page || note != TableDesk.note { try table.search.write(note, text) }
        try prepare(table)
        await table.search.start()
        if let size { table.controller.window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: size), display: true) }
        tv = try table.open(note)
        ext = try #require(tv.extensions.lazy.compactMap { $0 as? DropExtension }.first)
        transport.reply = { _, _ in DropSample.answer() }
        let transport = transport
        ext.environment = DropEnvironment(
            hasKey: { [weak self] in self?.hasKey == true }, canRead: { [weak self] in self?.canRead == true },
            client: { ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: transport) },
            maxTokens: { nil },
            read: { url in ReadPhoto(name: url.lastPathComponent, data: try Data(contentsOf: url), lines: DropSample.lines.map { .init(text: $0.0, spot: $0.1) }) },
            cut: { url, spot in
                guard let image = NSBitmapImageRep(data: try Data(contentsOf: url))?.cgImage else { throw ReadPhoto.Failure.noPhoto }
                return PhotoCut.cut(image, of: CGSize(width: image.width, height: image.height), spot)
            },
            delay: .milliseconds(40), isOptionDown: { [weak self] in self?.isOptionDown == true })
    }

    /// The table, with a target over it.
    func ready() async throws -> (model: NoteTableModel, target: DropTarget) {
        let model = try await table.table(tv)
        #expect(await until { ext.targets.count == 1 && ext.targets[0].target.frame.height > 60 }, "a target over the table")
        return (model, try #require(ext.targets.first?.target))
    }

    func until(_ condition: () -> Bool) async -> Bool {
        await table.search.eventually(seconds: 20) {
            table.search.desk.pump(0.01)
            return condition()
        }
    }

    func files() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: table.search.desk.vault.root.appendingPathComponent("Findings").path)) ?? [])
    }

    func close() {
        ext.stop()
        table.close()
        try? FileManager.default.removeItem(at: photo.deletingLastPathComponent())
    }
}

/// Gives a picture when somebody asks for it, and counts how often.
private final class PictureProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    private let data: Data
    private(set) var count = 0
    init(_ data: Data) { self.data = data }
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        count += 1
        item.setData(data, forType: type)
    }
}

private final class SeenPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [URL] = []
    var all: [URL] { lock.withLock { paths } }
    func add(_ url: URL) { lock.withLock { paths.append(url) } }
}

@MainActor
@Suite(.serialized) struct DropTests {
    private func note(_ d: DropDesk, _ name: String) throws -> MarkdownDocument { MarkdownDocument(parsing: try d.table.read("Findings/\(name).md")) }

    @Test func aPhotoHeldOverATableShowsItsRowsAndLettingGoAddsThem() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        let (model, target) = try await d.ready(), before = d.files(), page = d.tv.string, drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        #expect(target.draggingEntered(drag) == .copy && target.isTaken)
        // Nothing yet: maybe it only passes by.
        #expect(d.ext.work?.stage == .waiting && d.ext.ghost.isHidden)
        #expect(await d.until { d.ext.work?.stage == .ready }, "\(String(describing: d.ext.work?.stage))")
        #expect(target.draggingUpdated(drag) == .copy)
        let work = try #require(d.ext.work)
        #expect(!d.ext.ghost.isHidden && d.ext.ghost.frame.height > 100)
        #expect(d.ext.ghost.frame.width == d.ext.targets[0].host.frame.width && (d.ext.ghost.key as? DropExtension.Look)?.metrics == d.ext.targets[0].host.key as? NoteTableMetrics)
        #expect(work.sentence == "Let go to add 3 rows. Each keeps a link to its spot in the photo.")
        #expect(work.rows.map(\.name) == ["Shared password on the lab printer", "Door code on a sticky note", "Guest network named “guest-old”"])
        #expect(work.rows[0].values["severity"] == SortedValue("Medium", isGuess: true))
        // It is only drawn.
        #expect(d.files() == before && d.tv.string == page && model.total == 5)

        #expect(target.prepareForDragOperation(drag) && target.performDragOperation(drag))
        target.concludeDragOperation(drag)
        #expect(d.ext.ghost.isHidden && d.ext.work == nil && model.total == 8)
        #expect(d.files().subtracting(before) == ["Shared password on the lab printer.md", "Door code on a sticky note.md", "Guest network named “guest-old”.md", "walkthrough.png"])
        let door = try note(d, "Door code on a sticky note")
        #expect(door.value(for: "severity") == "High" && door.value(for: "source") == "walkthrough.png#70,180,480,46")
        #expect(door.list(for: "guessed") == ["severity: High", "status: Open"])
        #expect(try Data(contentsOf: d.table.search.desk.vault.root.appendingPathComponent("Findings/walkthrough.png")) == Data(contentsOf: d.photo))
        #expect(d.tv.string == page)

        // One ⌘Z for all of it.
        d.tv.undo(nil)
        #expect(await d.until { model.total == 5 })
        #expect(d.files() == before)
        #expect(d.transport.bodies.count == 1)
    }

    @Test func aGuessHasAQuestionMarkUntilItIsKeptOrChanged() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        let (model, target) = try await d.ready(), drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        _ = target.draggingEntered(drag)
        #expect(await d.until { d.ext.work?.stage == .ready })
        _ = target.performDragOperation(drag)
        func row(_ name: String) throws -> NoteRow { try #require(model.rows.first { $0.name == name }) }
        let severity = try #require(model.columns.first { $0.key == "severity" }), status = try #require(model.columns.first { $0.key == "status" })
        let door = "Door code on a sticky note", shared = "Shared password on the lab printer"
        var found = try row(door)
        #expect(model.shownText(found, severity) == "High?" && model.shownText(found, status) == "Open?")
        // The value itself is plain, so a filter finds it.
        #expect(model.text(found, severity) == "High")
        // Changed: no guess anymore. The other stays one.
        #expect(model.set("Low", .init(path: "Findings/\(door).md", column: "severity")))
        found = try row(door)
        #expect(model.shownText(found, severity) == "Low" && model.isGuess(found, status))
        #expect(try note(d, door).list(for: "guessed") == ["status: Open"])
        // The same word chosen again keeps it.
        #expect(model.set("Open", .init(path: "Findings/\(door).md", column: "status")))
        found = try row(door)
        #expect(model.shownText(found, status) == "Open" && !model.hasGuess(found))
        let kept = try note(d, door)
        #expect(kept.value(for: "guessed") == nil && kept.value(for: "status") == "Open")
        // All of a row at once, and back.
        model.keepGuesses(of: "Findings/\(shared).md")
        found = try row(shared)
        #expect(!model.hasGuess(found) && model.shownText(found, severity) == "Medium")
        #expect(try note(d, shared).value(for: "guessed") == nil)
        d.tv.undo(nil)
        #expect(model.hasGuess(try row(shared)))
        #expect(try note(d, shared).list(for: "guessed") == ["severity: Medium", "status: Open"])
        // It says the same when the index has read the notes.
        #expect(await d.until { (try? row(door)).map { model.shownText($0, severity) } == "Low" })
        // Changed in the note itself, it is the person's too. The other stays.
        #expect(model.hasGuess(try row(shared)))
        let file = "Findings/\(shared).md", text = try d.table.read(file)
        #expect(text.contains("\nseverity: Medium\n"))
        try d.table.search.write(file, text.replacingOccurrences(of: "\nseverity: Medium\n", with: "\nseverity: Low\n"))
        #expect(await d.until { (try? row(shared)).map { model.text($0, severity) } == "Low" })
        found = try row(shared)
        #expect(model.shownText(found, severity) == "Low" && model.shownText(found, status) == "Open?")
        let page = try d.table.read(file) as NSString, header = try #require(CanvasTypography.propertiesRange(in: page))
        let shownThere = ShownProperty.all(MarkdownDocument(parsing: page as String), in: page.substring(with: header) as NSString)
        #expect(shownThere.first { $0.key == "status" }?.text == "Open?" && shownThere.first { $0.key == "severity" }?.text.contains("?") == false)
    }

    /// ⇧⌘Z makes the rows once more, without asking the model, and ⌘Z then
    /// works as before.
    @Test func whatWasTakenBackCanBeDoneAgain() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        let (model, target) = try await d.ready(), before = d.files(), page = d.tv.string, drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        _ = target.draggingEntered(drag)
        #expect(await d.until { d.ext.work?.stage == .ready })
        _ = target.performDragOperation(drag)
        let after = d.files(), door = try d.table.read("Findings/Door code on a sticky note.md")
        #expect(after.count == before.count + 4)
        d.tv.insertText("More. ", replacementRange: NSRange(location: (page as NSString).range(of: "Two of these").location, length: 0))
        let typed = d.tv.string
        for turn in 0..<3 {
            d.tv.undo(nil)
            #expect(d.tv.string == page && d.files() == after, "\(turn)")
            d.tv.undo(nil)
            #expect(d.files() == before && model.total == 5 && d.tv.undoManager?.canRedo == true, "\(turn)")
            // The index has seen that they are gone.
            if turn == 1 { await d.table.settle() }
            d.tv.redo(nil)
            #expect(d.files() == after && model.total == 8 && d.tv.string == page, "\(turn)")
            #expect(try d.table.read("Findings/Door code on a sticky note.md") == door)
            // What was typed after it is still ahead.
            d.tv.redo(nil)
            #expect(d.tv.string == typed, "\(turn)")
        }
        #expect(d.tv.undoManager?.canRedo == false && d.transport.bodies.count == 1)
        model.load()
        #expect(await d.until { !model.isLoading })
        #expect(model.rows.filter { $0.name.hasPrefix("Door code") }.count == 1 && model.total == 8)
    }

    /// The index hears of a ⌘Z a moment later, and its count is too high until then.
    @Test func rowsThatWereTakenBackAreNotCounted() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        let (model, target) = try await d.ready(), before = d.files(), drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        _ = target.draggingEntered(drag)
        #expect(await d.until { d.ext.work?.stage == .ready })
        _ = target.performDragOperation(drag)
        // The index has the new rows.
        let reader = try #require(d.table.search.index.reader), query = NoteRowQuery(base: BaseFile(parsing: TableDesk.base), view: 0, limit: 50)
        #expect(await d.table.search.eventually { try await reader.rows(query, includePrivate: true).total == 8 })
        d.tv.undo(nil)
        #expect(d.files() == before && model.total == 5)
        model.load()
        #expect(await d.until { !model.isLoading })
        #expect(model.rows.count == 5 && model.total == 5)
    }

    /// Keeping or changing the guesses, and undoing that, leaves the note as
    /// it was made, so the drop can still be undone.
    @Test func theDropCanBeUndoneAfterItsGuessesWereKeptAndThatWasUndone() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        let (model, target) = try await d.ready(), before = d.files(), path = "Findings/Door code on a sticky note.md"
        for keeps in [true, false] {
            let drag = FakeDrag(file: d.photo)
            defer { drag.end() }
            _ = target.draggingEntered(drag)
            #expect(await d.until { d.ext.work?.stage == .ready })
            _ = target.performDragOperation(drag)
            let made = try d.table.read(path)
            if keeps { model.keepGuesses(of: path) } else {
                #expect(model.set("Low", .init(path: path, column: "severity")) && model.set("Fixed", .init(path: path, column: "status")))
                d.tv.undo(nil)
            }
            #expect(try d.table.read(path) != made)
            d.tv.undo(nil)
            #expect(try d.table.read(path) == made)
            d.tv.undo(nil)
            #expect(d.files() == before && model.notice == nil && model.total == 5, "\(keeps)")
        }
    }

    /// A table added above the one that waits for its rows doesn't get them.
    @Test func theRowsStayWithTheirTableWhenAnotherComesAboveIt() async throws {
        let d = try await DropDesk {
            try $0.search.write("Other/Other.base", TableDesk.base.replacingOccurrences(of: "Findings", with: "Other"))
            try $0.search.write("Other/One.md", "---\nseverity: Low\nstatus: Open\n---\n")
        }
        defer { d.close() }
        d.transport.delay = { _ in 300 }
        let (model, target) = try await d.ready(), before = d.files(), drag = FakeDrag(file: d.photo), page = d.tv.string
        defer { drag.end() }
        func others() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: d.table.search.desk.vault.root.appendingPathComponent("Other").path)) ?? []).sorted() }
        _ = target.draggingEntered(drag)
        #expect(target.performDragOperation(drag))
        target.draggingEnded(drag)
        d.tv.insertText("![[Other.base]]\n\n", replacementRange: NSRange(location: (page as NSString).range(of: "Two of these").location, length: 0))
        #expect(await d.until { d.ext.targets.count == 2 && d.ext.work?.stage == .ready })
        #expect(d.ext.targets[1].model === model && d.ext.work?.model === model && d.ext.targets[0].model.source == .file(target: "Other.base", view: nil))
        // And it goes again, with the rows still there.
        d.tv.undo(nil)
        #expect(await d.until { d.ext.targets.count == 1 })
        #expect(d.ext.targets[0].model === model && d.ext.work?.stage == .ready && !d.ext.ghost.isHidden)
        d.tv.redo(nil)
        #expect(await d.until { d.ext.targets.count == 2 })
        // The table's own line says something else by now: nothing is added.
        let work = try #require(d.ext.work), line = (d.tv.string as NSString).range(of: "![[Findings.base]]")
        d.tv.insertText("![[Other.base]]", replacementRange: line)
        #expect(await d.until { model.source == .file(target: "Other.base", view: nil) })
        #expect(!work.add() && model.notice?.contains("nothing was added") == true && d.files() == before && others() == ["One.md", "Other.base"])
        d.tv.undo(nil)
        #expect(await d.until { model.source == .file(target: "Findings.base", view: nil) && model.isReady })
        #expect(work.add() && d.files().count == before.count + 4 && others() == ["One.md", "Other.base"])
    }

    /// It would have put its path in the note.
    @Test func aSecondPhotoIsToldToWait() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        d.transport.delay = { _ in 200 }
        let (model, target) = try await d.ready(), before = d.files(), page = d.tv.string, first = FakeDrag(file: d.photo)
        defer { first.end() }
        let other = d.photo.deletingLastPathComponent().appendingPathComponent("second.png")
        try DropSample.photo().write(to: other)
        _ = target.draggingEntered(first)
        #expect(target.performDragOperation(first))
        target.draggingEnded(first)
        let work = try #require(d.ext.work), second = FakeDrag(file: other)
        defer { second.end() }
        #expect(target.draggingEntered(second) == .copy && target.isTaken)
        #expect(target.prepareForDragOperation(second) && target.performDragOperation(second))
        target.draggingEnded(second)
        #expect(d.ext.work === work && work.hasRefusedOther && d.tv.string == page)
        #expect(await d.until { work.stage == .ready })
        #expect(work.sentence == "3 rows read in the photo. " + PhotoRows.oneAtATime)
        // ⌥ is an ordinary drop, as always.
        d.isOptionDown = true
        #expect(!d.ext.takes(second, at: target))
        d.isOptionDown = false
        #expect(d.files() == before && d.ext.escape() && d.transport.bodies.count == 1)
        // Now it is its turn. One that came to nothing makes way at once.
        d.transport.reply = { _, _ in "no list" }
        #expect(d.ext.takes(second, at: target))
        d.ext.letGo(target)
        #expect(await d.until { if case .failed = d.ext.work?.stage { true } else { false } })
        d.transport.reply = { _, _ in DropSample.answer() }
        let third = FakeDrag(file: d.photo)
        defer { third.end() }
        #expect(d.ext.takes(third, at: target) && d.ext.work?.isLetGo == false)
        #expect(await d.until { d.ext.work?.stage == .ready })
        d.ext.letGo(target)
        #expect(model.total == 8 && d.tv.string == page)
    }

    @Test func movingAwayLeavesNothing() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        let (model, target) = try await d.ready(), before = d.files(), room = d.tv.sideRoom, drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        // Gone before the moment is over: nothing was read and nothing asked.
        _ = target.draggingEntered(drag)
        target.draggingExited(drag)
        #expect(d.ext.work == nil)
        try await Task.sleep(for: .milliseconds(120))
        #expect(d.transport.bodies.isEmpty)
        _ = target.draggingEntered(drag)
        #expect(await d.until { d.ext.work?.stage == .ready })
        target.draggingExited(drag)
        #expect(d.ext.ghost.isHidden && d.ext.list == nil && d.tv.sideRoom == room && d.ext.work == nil)
        #expect(d.files() == before && model.total == 5)
        #expect(target.frame.width == d.ext.targets[0].host.frame.width)
        // It comes back: the answer is still good.
        _ = target.draggingEntered(drag)
        #expect(d.ext.work?.stage == .ready && !d.ext.ghost.isHidden && d.transport.bodies.count == 1)
        target.draggingEnded(drag)
        #expect(d.ext.ghost.isHidden && d.files() == before)
    }

    @Test func rowsThatNobodyHasSeenWaitForAYes() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        d.transport.delay = { _ in 150 }
        let (model, target) = try await d.ready(), before = d.files()
        func drop() async throws {
            let drag = FakeDrag(file: d.photo)
            defer { drag.end() }
            _ = target.draggingEntered(drag)
            #expect(target.performDragOperation(drag))
            target.concludeDragOperation(drag)
            target.draggingEnded(drag)
            #expect(d.ext.work?.isLetGo == true && d.files() == before)
        }
        try await drop()
        #expect(await d.until { d.ext.work?.stage == .ready })
        #expect(d.ext.work?.sentence.hasPrefix("3 rows read in the photo.") == true && d.files() == before && !d.ext.ghost.isHidden)
        #expect(d.ext.escape())
        #expect(d.ext.ghost.isHidden && d.files() == before && !d.ext.escape())
        // Another photo by the same name is read anew.
        try (DropSample.photo() + [0]).write(to: d.photo)
        try await drop()
        #expect(await d.until { d.ext.work?.stage == .ready })
        let enter = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: d.tv.window?.windowNumber ?? 0, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(d.ext.work?.addsWithReturn == true && d.ext.keyDown(enter))
        #expect(model.total == 8 && d.files().count == before.count + 4 && !d.ext.keyDown(enter))
    }

    /// Return is a yes only for whoever is still at the photo.
    @Test func returnIsANewLineForWhoeverWritesOn() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        d.transport.delay = { _ in 100 }
        let (model, target) = try await d.ready(), before = d.files()
        let enter = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: d.tv.window?.windowNumber ?? 0, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        for step in ["types", "moves"] {
            // Another photo each time, so that nobody has seen its rows yet.
            try (DropSample.photo() + Data(step.utf8)).write(to: d.photo)
            let drag = FakeDrag(file: d.photo), title = (d.tv.string as NSString).range(of: "Two of these")
            defer { drag.end() }
            d.tv.setSelectedRange(NSRange(location: title.location, length: 0))
            _ = target.draggingEntered(drag)
            #expect(target.performDragOperation(drag))
            target.draggingEnded(drag)
            if step == "types" { d.tv.insertText("More words. ", replacementRange: d.tv.selectedRange()) } else { d.tv.setSelectedRange(NSRange(location: title.location + 3, length: 0)) }
            #expect(await d.until { d.ext.work?.stage == .ready })
            #expect(d.ext.work?.addsWithReturn == false && !d.ext.keyDown(enter), "\(step)")
            #expect(model.total == 5 && d.files() == before && !d.ext.ghost.isHidden)
            #expect(d.ext.escape())
        }
    }

    @Test func anotherNoteTakesTheRowsThatWaitAway() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        d.transport.delay = { _ in 100 }
        let (_, target) = try await d.ready(), before = d.files(), drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        _ = target.draggingEntered(drag)
        _ = target.performDragOperation(drag)
        #expect(d.controller.openNote(path: "Scratch/Larkspur kickoff.md"))
        #expect(await d.until { d.ext.work == nil && d.ext.targets.isEmpty })
        try await Task.sleep(for: .milliseconds(200))
        #expect(d.ext.ghost.isHidden && d.files() == before)
    }

    /// ⌥, no key, no recognizer, and anything that is no photo: what a drop
    /// does today.
    @Test func otherDropsAreLeftAlone() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        let (_, target) = try await d.ready(), drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        (d.isOptionDown, d.hasKey, d.canRead) = (true, true, true)
        #expect(!d.ext.takes(drag, at: target))
        (d.isOptionDown, d.hasKey, d.canRead) = (false, false, true)
        #expect(!d.ext.takes(drag, at: target))
        (d.isOptionDown, d.hasKey, d.canRead) = (false, true, false)
        #expect(!d.ext.takes(drag, at: target))
        d.canRead = true
        for name in ["report.pdf", "notes.md", "folder"] {
            let other = FakeDrag(file: d.photo.deletingLastPathComponent().appendingPathComponent(name))
            #expect(!d.ext.takes(other, at: target), "\(name)")
            other.end()
        }
        let words = FakeDrag(text: "just words")
        #expect(!d.ext.takes(words, at: target))
        words.end()
        let two = FakeDrag()
        two.board.writeObjects([d.photo as NSURL, d.photo.deletingLastPathComponent().appendingPathComponent("b.png") as NSURL])
        #expect(!d.ext.takes(two, at: target))
        two.end()
        #expect(d.ext.work == nil && d.transport.bodies.isEmpty)
        #expect(d.ext.takes(drag, at: target))
        d.ext.left(target)
        // ⌥ pressed on the way: the rows go, and it is an ordinary drop.
        _ = target.draggingEntered(drag)
        #expect(await d.until { d.ext.work?.stage == .ready })
        d.isOptionDown = true
        // The app does this once it runs; a test never gets there.
        d.tv.updateDragTypeRegistration()
        #expect(target.draggingUpdated(drag) == .copy && !target.isTaken && target.other === d.tv)
        #expect(d.ext.ghost.isHidden && d.ext.work == nil)
        target.draggingExited(drag)
    }

    /// The model is not there, or finds no list: an ordinary drop, and it is
    /// not asked over and over while the photo is held.
    @Test func aPhotoWithoutRowsIsAnOrdinaryDrop() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        d.transport.reply = { _, _ in "no list" }
        let (_, target) = try await d.ready(), drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        #expect(d.ext.takes(drag, at: target))
        #expect(await d.until { if case .failed = d.ext.work?.stage { true } else { false } })
        #expect(d.ext.ghost.isHidden && d.ext.list == nil)
        #expect(!d.ext.takes(drag, at: target))
        d.ext.left(target)
        for _ in 0..<5 { #expect(!d.ext.takes(drag, at: target)) }
        #expect(d.transport.bodies.count == 1)
        // Let go before that was known: it says so instead of doing nothing.
        let next = FakeDrag(file: d.photo)
        defer { next.end() }
        #expect(d.ext.takes(next, at: target))
        d.ext.letGo(target)
        #expect(await d.until { if case .failed = d.ext.work?.stage { true } else { false } })
        #expect(!d.ext.ghost.isHidden && d.ext.work?.sentence.contains("Nothing was added") == true)
        #expect(d.ext.escape() && d.ext.ghost.isHidden)
        // Or it is put there after all, by its path, as other drops are, and
        // the table stays one.
        let last = FakeDrag(file: d.photo), page = d.tv.string
        defer { last.end() }
        #expect(d.ext.takes(last, at: target))
        d.ext.letGo(target)
        #expect(await d.until { if case .failed = d.ext.work?.stage { true } else { false } })
        d.ext.placePath()
        #expect(d.tv.string == page.replacingOccurrences(of: "![[Findings.base]]\n", with: "![[Findings.base]]\n\(d.photo.path)\n") && d.ext.ghost.isHidden)
        d.tv.undo(nil)
        #expect(d.tv.string == page)
    }

    /// A picture that is no file, as from a web page.
    @Test func aPictureIsReadOnlyOnceItWasHeld() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        let bitmap = try #require(NSBitmapImageRep(data: DropSample.photo())), provider = PictureProvider(try #require(bitmap.tiffRepresentation))
        func drag() -> FakeDrag {
            let drag = FakeDrag(), item = NSPasteboardItem()
            item.setDataProvider(provider, forTypes: [.tiff])
            drag.board.writeObjects([item])
            return drag
        }
        let (model, target) = try await d.ready(), first = drag()
        #expect(DropThing.photo(on: first.board) == .picture)
        // No key, or it only passes by: nobody looks at it.
        d.hasKey = false
        #expect(!d.ext.takes(first, at: target))
        d.hasKey = true
        #expect(d.ext.takes(first, at: target))
        d.ext.left(target)
        try await Task.sleep(for: .milliseconds(100))
        #expect(provider.count == 0)
        first.end()
        // Let go at once: it is taken before the drag is over.
        let second = drag(), seen = SeenPaths(), lines = DropSample.lines
        d.ext.environment.read = { url in
            seen.add(url)
            return ReadPhoto(name: url.lastPathComponent, data: try Data(contentsOf: url), lines: lines.map { .init(text: $0.0, spot: $0.1) })
        }
        _ = target.draggingEntered(second)
        #expect(target.performDragOperation(second))
        second.board.clearContents()
        second.end()
        #expect(await d.until { d.ext.work?.stage == .ready }, "\(String(describing: d.ext.work?.stage))")
        #expect(provider.count == 1)
        let copy = try #require(seen.all.first)
        #expect(await d.until { !FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path) })
        let enter = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(d.ext.keyDown(enter) && model.total == 8)
        let kept = try Data(contentsOf: d.table.search.desk.vault.root.appendingPathComponent("Findings/Photo.png"))
        #expect(kept.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    /// Cells of a spreadsheet come as words and as a picture of them.
    @Test func wordsWithAPictureOfThemAreWords() throws {
        let picture = try DropSample.photo()
        for (text, isPhoto) in [("cell one\tcell two", false), ("cell", false), ("https://example.com/a.png", true), ("https://example.com/a.png and more", false), ("", true)] {
            let drag = FakeDrag(), item = NSPasteboardItem()
            defer { drag.end() }
            item.setData(picture, forType: .png)
            item.setString(text, forType: .string)
            drag.board.writeObjects([item])
            #expect(DropThing.photo(on: drag.board) == (isPhoto ? .picture : nil), "\(text)")
        }
    }

    /// The same password in two rows makes it a word of its column.
    @Test func thePasswordsOfAColumnAreNotSent() async throws {
        let words = ["Tr0ub4dor&3x", "C0rrect!horse7", "Zx9$kkP2wq"]
        let d = try await DropDesk {
            try $0.search.write("Findings/Findings.base", TableDesk.base.replacingOccurrences(of: "      - owner\n", with: "      - owner\n      - password\n      - api_key\n"))
            for index in 0..<6 {
                try $0.search.write("Findings/Shared \(index).md", "---\nnumber: \(index + 10)\nseverity: Low\nstatus: Open\nowner: Ada\npassword: \(words[index % 3])\napi_key: \(words[index % 3])\n---\n")
            }
        }
        defer { d.close() }
        let (model, target) = try await d.ready(), drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        let secret = try #require(model.columns.first { $0.key == "password" })
        #expect(Set(model.choices(secret)) == Set(words))
        _ = target.draggingEntered(drag)
        #expect(await d.until { d.ext.work?.stage == .ready })
        let sent = try #require(d.transport.bodies.first)
        for word in words { #expect(!sent.contains(word), "\(word)") }
        #expect(!sent.contains("- password") && !sent.contains("- api_key") && sent.contains("- severity") && sent.contains("- status"))
        target.draggingExited(drag)
    }

    /// People write a label above its password. The numbers of the lines must
    /// not part them.
    @Test func aPasswordBelowItsLabelIsNotSent() async throws {
        let labels = ["Guest wifi password", "Password:", "pw", "admin password", "API key"]
        for label in labels { #expect(PhotoRows.covered([label, "Tr0ub4dor&3x9", "Door code"]) == [label, BlackOut.mark, "Door code"], "\(label)") }
        let d = try await DropDesk()
        defer { d.close() }
        d.ext.environment.read = { _ in
            ReadPhoto(name: "a.png", data: Data([1]), lines: ["Guest wifi password", "Tr0ub4dor&3x9", "Door code on a sticky note"].map { .init(text: $0, spot: PhotoSpot(x: 0, y: 0, width: 9, height: 9)) })
        }
        let (_, target) = try await d.ready(), drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        _ = target.draggingEntered(drag)
        #expect(await d.until { d.transport.bodies.count == 1 && d.ext.work?.stage != .reading })
        let sent = try #require(d.transport.bodies.first)
        #expect(sent.contains("Guest wifi password") && sent.contains(BlackOut.mark) && !sent.contains("Tr0ub4dor"))
        target.draggingExited(drag)
    }

    /// The list at the right must not have the text above the table laid out
    /// anew: the table would go away from under the photo.
    @Test func theTableStaysUnderThePointer() async throws {
        let saved = ContextSettings.shared.fontSize
        defer {
            ContextSettings.shared.fontSize = saved
            ContextTheme.themeChanged()
        }
        let words = (0..<30).map { "Paragraph \($0). " + TableDesk.words }.joined(separator: "\n\n")
        for (width, size, isListed) in [(1180, 18, true), (1160, 18, false), (1180, 22, false), (1400, 18, true), (1000, 18, false)] {
            ContextSettings.shared.fontSize = CGFloat(size)
            ContextTheme.themeChanged()
            let d = try await DropDesk("# Larkspur findings\n\n" + words + "\n\n![[Findings.base]]\n\n" + words + "\n", size: NSSize(width: width, height: 760))
            defer { d.close() }
            let (_, target) = try await d.ready(), host = d.ext.targets[0].host, drag = FakeDrag(file: d.photo)
            defer { drag.end() }
            func top() -> CGFloat { host.frame.minY - d.tv.visibleRect.minY }
            // Until it stands still 150 below the top of what is seen: lines
            // that come near are measured, and move it.
            for _ in 0..<20 where abs(top() - 150) > 0.5 {
                d.tv.scroll(NSPoint(x: 0, y: host.frame.minY - 150))
                await d.table.settle()
            }
            #expect(abs(top() - 150) <= 0.5)
            let before = top(), column = d.tv.textContainer?.size.width
            _ = target.draggingEntered(drag)
            #expect(await d.until { d.ext.work?.stage == .ready })
            await d.table.settle()
            #expect((d.ext.list != nil) == isListed, "\(width) at \(size)")
            #expect(abs(top() - before) < 1 && d.tv.textContainer?.size.width == column, "\(width) at \(size): \(before), then \(top())")
            #expect(target.frame.contains(NSPoint(x: d.ext.ghost.frame.midX, y: d.tv.visibleRect.minY + 200)))
            target.draggingExited(drag)
            await d.table.settle()
            #expect(d.ext.list == nil && d.tv.sideRoom == 0 && abs(top() - before) < 1, "\(width) at \(size): \(before), at the end \(top())")
        }
    }

    @Test func aRowIsCalledWhatThePhotoSays() {
        #expect(PhotoRows.fileName("iPhone in the lobby is unlocked") == "iPhone in the lobby is unlocked")
        #expect(PhotoRows.fileName("printer: shared pw") == "printer – shared pw")
    }

    @Test func aPrivateNoteIsNeverSent() async throws {
        let d = try await DropDesk("---\nprivate: true\n---\n# Larkspur findings\n\n![[Findings.base]]\n")
        defer { d.close() }
        let (_, target) = try await d.ready(), drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        #expect(!d.ext.takes(drag, at: target))
        #expect(d.ext.work == nil && d.transport.bodies.isEmpty)
    }

    /// It was made private after the photo was read, and right before sending.
    @Test func aNoteMadePrivateMeanwhileIsNotSent() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        let (_, target) = try await d.ready(), drag = FakeDrag(file: d.photo), url = d.table.search.desk.vault.root.appendingPathComponent(TableDesk.note)
        defer { drag.end() }
        let words = TableDesk.words
        d.ext.environment.read = { _ in
            try Data(("---\nprivate: true\n---\n" + words).utf8).write(to: url)
            return ReadPhoto(name: "a.png", data: Data([1]), lines: DropSample.lines.map { .init(text: $0.0, spot: $0.1) })
        }
        #expect(d.ext.takes(drag, at: target))
        #expect(await d.until { if case .failed = d.ext.work?.stage { true } else { d.ext.work == nil } })
        #expect(d.transport.bodies.isEmpty)
    }

    @Test func theModelSeesNoWordsOfPrivateRowsAndNoPhoto() async throws {
        let d = try await DropDesk { try $0.search.write("Findings/Secret one.md", "---\nprivate: true\nseverity: Halden-only\nstatus: Halden-only\n---\n# Secret one\n") }
        defer { d.close() }
        let (_, target) = try await d.ready(), drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        _ = target.draggingEntered(drag)
        #expect(await d.until { d.ext.work?.stage == .ready })
        let sent = try #require(d.transport.bodies.first)
        #expect(sent.contains("Shared password on the lab printer") && sent.contains("Medium"))
        #expect(!sent.contains("Halden") && !sent.contains("Secret one") && !sent.contains("image") && !sent.contains(d.photo.path))
        target.draggingExited(drag)
    }

    @Test func aClickOnARowShowsWhereItWasRead() async throws {
        let d = try await DropDesk()
        defer { d.close() }
        let (model, target) = try await d.ready(), drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        _ = target.draggingEntered(drag)
        #expect(await d.until { d.ext.work?.stage == .ready })
        _ = target.performDragOperation(drag)
        let row = try #require(model.rows.first { $0.name.hasPrefix("Door code") }), source = try #require(model.photo(of: row))
        #expect(source == PhotoSource(photo: "walkthrough.png", spot: DropSample.lines[2].1))
        #expect(await model.find(source, of: row)?.lastPathComponent == "walkthrough.png")
        model.press(row)
        #expect(await d.until { d.ext.popover?.isShown == true })
        d.ext.popover?.close()
        // The photo can't be opened, or is gone: it says so, and the row is a
        // note like any other.
        var opened: [String] = []
        model.open = { opened.append($0) }
        let photo = d.table.search.desk.vault.root.appendingPathComponent("Findings/walkthrough.png")
        try Data("no photo".utf8).write(to: photo)
        model.press(row)
        #expect(await d.until { model.notice?.contains("couldn’t be opened") == true && opened == [row.path] })
        opened = []
        try FileManager.default.removeItem(at: photo)
        model.press(row)
        #expect(await d.until { model.notice?.contains("isn’t in your notes") == true && opened == [row.path] })
        opened = []
        // A row without a photo opens its note.
        let other = try #require(model.rows.first { model.photo(of: $0) == nil })
        model.press(other)
        #expect(opened == [other.path])
    }

    @Test func theCutHoldsItsSpot() throws {
        let image = try #require(NSBitmapImageRep(data: DropSample.photo())?.cgImage), size = CGSize(width: 720, height: 340)
        for (_, spot) in DropSample.lines + [("", PhotoSpot(x: 0, y: 0, width: 5, height: 5)), ("", PhotoSpot(x: 715, y: 335, width: 5, height: 5)), ("", PhotoSpot(x: 0, y: 0, width: 720, height: 340))] {
            let cut = PhotoCut.cut(image, of: size, spot), part = try #require(cut.spot)
            #expect(CGRect(x: -0.001, y: -0.001, width: 1.002, height: 1.002).contains(part), "\(spot)")
            #expect(abs(part.width * CGFloat(cut.image.width) - CGFloat(spot.width)) < 1.5)
        }
        #expect(PhotoCut.cut(image, of: size, PhotoSpot(x: 700, y: 0, width: 100, height: 10)).spot == nil)
    }

    @Test func onlyWhatAProgramPrintsIsAnError() {
        for text in ["TypeError: undefined is not a function", "main.swift:12:3: error: cannot find 'x' in scope", "error[E0382]: borrow of moved value", "app.ts(12,3): error TS2345: no",
                     "Traceback (most recent call last):\n  File \"a.py\", line 3\nKeyError: 'x'", "java.lang.IllegalStateException: closed", "panic: runtime error: index out of range"] {
            #expect(DropThing.error(in: text) == .error(text), "\(text)")
        }
        for text in ["", "error", "let x = 3", "throw new TypeError(\"no\")", "// an error: fix this", "if (error) { return }", "The error was mine.", "case .error: break", "catch (e) { console.error(e) }",
                     "const error = 1\nconst b = 2", String(repeating: "a", count: 9_000)] {
            #expect(DropThing.error(in: text) == nil, "\(text.prefix(40))")
        }
    }

    /// The end of the table is far below what is on the screen.
    @Test func theRowsAreShownWhereTheyCanBeSeen() async throws {
        let d = try await DropDesk(size: NSSize(width: 760, height: 480)) { desk in
            for index in 0..<30 { try desk.search.write("Findings/Finding \(index).md", "---\nnumber: \(index + 10)\nseverity: Low\nstatus: Open\nowner: Ada\n---\n") }
        }
        defer { d.close() }
        let (_, target) = try await d.ready(), drag = FakeDrag(file: d.photo)
        defer { drag.end() }
        _ = target.draggingEntered(drag)
        #expect(await d.until { d.ext.work?.stage == .ready })
        let seen = d.tv.visibleRect, ghost = d.ext.ghost.frame
        #expect(ghost.height > 100 && ghost.minY >= seen.minY && ghost.maxY <= seen.maxY + 1, "\(ghost) in \(seen)")
        // No room for the list beside such a page.
        #expect(d.ext.list == nil && d.tv.sideRoom == 0)
        target.draggingExited(drag)
    }

    // MARK: - The target

    private final class Below: NSView {
        var seen: [String] = []
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { seen.append("entered"); return .copy }
        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { seen.append("updated"); return .copy }
        override func draggingExited(_ sender: (any NSDraggingInfo)?) { seen.append("exited") }
        override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { seen.append("prepare"); return true }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { seen.append("perform"); return true }
        override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) { seen.append("conclude") }
        override func draggingEnded(_ sender: any NSDraggingInfo) { seen.append("ended") }
    }

    private final class Taker: DropTaker {
        var wants = false
        var seen: [String] = []
        func takes(_ drag: any NSDraggingInfo, at target: DropTarget) -> Bool { wants }
        func left(_ target: DropTarget) { seen.append("left") }
        func letGo(_ target: DropTarget) { seen.append("let go") }
        func ended(_ target: DropTarget) { seen.append("ended") }
    }

    @Test func aDragThatNoRuleWantsGoesOnAsIfNothingWereThere() {
        let below = Below(frame: NSRect(x: 0, y: 0, width: 100, height: 100)), taker = Taker(), target = DropTarget([.fileURL], taker: taker), between = NSView()
        below.registerForDraggedTypes([.fileURL])
        below.addSubview(between)
        between.addSubview(target)
        target.frame = below.bounds
        let drag = FakeDrag(file: URL(fileURLWithPath: "/tmp/none.png"))
        defer { drag.end() }
        #expect(target.hitTest(NSPoint(x: 5, y: 5)) == nil)
        #expect(target.draggingEntered(drag) == .copy && target.draggingUpdated(drag) == .copy)
        #expect(target.prepareForDragOperation(drag) && target.performDragOperation(drag))
        target.concludeDragOperation(drag)
        #expect(below.seen == ["entered", "updated", "updated", "prepare", "perform", "conclude"] && taker.seen.isEmpty)
        // ⌥ pressed and let go again on the way.
        below.seen = []
        taker.wants = true
        #expect(target.draggingEntered(drag) == .copy && below.seen.isEmpty)
        taker.wants = false
        _ = target.draggingUpdated(drag)
        #expect(below.seen == ["entered"] && taker.seen == ["left"])
        taker.wants = true
        _ = target.draggingUpdated(drag)
        #expect(below.seen == ["entered", "exited"])
        #expect(target.performDragOperation(drag))
        target.concludeDragOperation(drag)
        target.draggingEnded(drag)
        #expect(below.seen == ["entered", "exited"] && taker.seen == ["left", "let go", "ended"])
    }

    // MARK: - An error on a file

    private static let code = "{\n  \"host\": \"lk-1\",\n  \"ports\": [22, 443]\n}\n"
    private static let broken = "{\n  \"host\": \"lk-1\"\n  \"ports\": [22, 443]\n}\n"
    fileprivate static let message = "SyntaxError: Expected ',' or '}' after property value in JSON at line 3"

    fileprivate func fixDesk(_ text: String = broken, name: String = "Work/hosts.json", front: [String: String] = [:]) async throws -> (desk: FileDesk, tv: ContextTextView, fix: FixDrop, transport: WriterTransport) {
        CodeFilePane.install()
        CodePageParts.register(id: DropFeature.id) { FixDrop($0) }
        let desk = try FileDesk { root in
            for (path, text) in front.merging([name: text], uniquingKeysWith: { $1 }) { try SampleFiles.write(Data(text.utf8), path, in: root) }
        }
        try await desk.open(name)
        func page() -> ContextTextView? { desk.views(ContextTextView.self).first { $0.window != nil && $0.extensions.contains { $0 is FixDrop } } }
        try await codeUntil("the page") { page() != nil }
        let tv = try #require(page()), fix = try #require(tv.extensions.lazy.compactMap { $0 as? FixDrop }.first), transport = WriterTransport()
        transport.reply = { _, _ in #"{"summary": "A comma was missing after the host.", "changes": [{"find": "\"lk-1\"", "replace": "\"lk-1\","}]}"# }
        fix.environment = DropEnvironment(
            hasKey: { true }, canRead: { false }, client: { ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "m"), apiKey: "k", transport: transport) },
            maxTokens: { nil }, read: { _ in throw ReadPhoto.Failure.noPhoto }, cut: { _, _ in throw ReadPhoto.Failure.noPhoto }, delay: .milliseconds(20), isOptionDown: { false })
        return (desk, tv, fix, transport)
    }

    @Test func anErrorOnItsFileShowsTheFixFirst() async throws {
        let (desk, tv, fix, transport) = try await fixDesk()
        defer { desk.end() }
        let target = try #require(fix.target), drag = FakeDrag(text: Self.message)
        defer { drag.end() }
        #expect(target.draggingEntered(drag) == .copy)
        try await codeUntil("held") { fix.work?.stage == .held }
        // Nothing is asked while it is only held.
        #expect(transport.bodies.isEmpty)
        #expect(target.performDragOperation(drag))
        target.concludeDragOperation(drag)
        try await codeUntil("the fix") { fix.work?.stage == .ready }
        #expect(tv.string == Self.broken)
        #expect(fix.work?.lines.map(\.text) == ["  \"host\": \"lk-1\"", "  \"host\": \"lk-1\","] && fix.work?.lines.map(\.kind) == [.removed, .added])
        fix.apply()
        #expect(tv.string == Self.code && fix.work == nil)
        tv.undo(nil)
        #expect(tv.string == Self.broken)
        #expect(transport.bodies.count == 1 && transport.bodies[0].contains("SyntaxError") && transport.bodies[0].contains("hosts.json"))
    }

    @Test func aFixIsNotPutInAFileThatChanged() async throws {
        let (desk, tv, fix, _) = try await fixDesk()
        defer { desk.end() }
        let target = try #require(fix.target), drag = FakeDrag(text: Self.message)
        defer { drag.end() }
        #expect(fix.takes(drag, at: target))
        fix.letGo(target)
        try await codeUntil("the fix") { fix.work?.stage == .ready }
        #expect(fix.work?.appliesWithReturn == true)
        tv.insertText("\n", replacementRange: NSRange(location: 0, length: 0))
        // Return is a new line for whoever writes on.
        let enter = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(!fix.keyDown(enter) && fix.work?.stage == .ready)
        fix.apply()
        #expect(fix.work?.stage == .outdated && tv.string == "\n" + Self.broken)
        #expect(fix.escape() && fix.work == nil && !fix.escape())
    }

    @Test func otherTextOnAFileGoesInItAsAlways() async throws {
        let (desk, tv, fix, transport) = try await fixDesk()
        defer { desk.end() }
        let target = try #require(fix.target)
        for text in ["\"seen\": 3,", "const error = 1"] {
            let drag = FakeDrag(text: text)
            #expect(!fix.takes(drag, at: target))
            drag.end()
        }
        // Text moved within the page is the page's own, whatever it says.
        let own = FakeDrag(text: Self.message)
        own.draggingSource = tv
        #expect(!fix.takes(own, at: target))
        own.end()
        for turn in 0..<2 {
            let drag = FakeDrag(text: Self.message)
            if turn == 0 { fix.environment.hasKey = { false } } else { (fix.environment.hasKey, fix.environment.isOptionDown) = ({ true }, { true }) }
            #expect(!fix.takes(drag, at: target))
            drag.end()
        }
        #expect(fix.work == nil && transport.bodies.isEmpty)
        // It is put in the file, as if the target weren't there.
        tv.updateDragTypeRegistration()
        let drag = FakeDrag(text: Self.message)
        defer { drag.end() }
        drag.draggingLocation = tv.convert(NSPoint(x: tv.textContainerOrigin.x + 2, y: tv.textContainerOrigin.y + 5), to: nil)
        #expect(target.draggingEntered(drag) == .copy && target.other === tv)
        #expect(target.prepareForDragOperation(drag) && target.performDragOperation(drag))
        target.concludeDragOperation(drag)
        #expect(tv.string.contains(Self.message) && tv.string.count == Self.broken.count + Self.message.count)
    }

    @Test func aHiddenFileIsNeverSent() async throws {
        let (desk, _, fix, transport) = try await fixDesk()
        defer { desk.end() }
        let target = try #require(fix.target), drag = FakeDrag(text: Self.message)
        defer { drag.end() }
        #expect(fix.takes(drag, at: target))
        try await codeUntil("held") { fix.work?.stage == .held }
        // Marked private while it was held.
        try SampleFiles.write(Data("---\nsource: hosts.json\nprivate: true\n---\n".utf8), "Work/hosts.json.md", in: desk.vault.root)
        fix.letGo(target)
        try await codeUntil("no") { if case .failed = fix.work?.stage { true } else { false } }
        #expect(transport.bodies.isEmpty)
        fix.stop()
        let next = FakeDrag(text: Self.message)
        defer { next.end() }
        #expect(fix.takes(next, at: target))
        try await codeUntil("no") { fix.work?.stage == .refused }
        // From here on it is an ordinary drop, and not asked about again.
        #expect(!fix.takes(next, at: target))
        fix.left(target)
        #expect(!fix.takes(next, at: target) && transport.bodies.isEmpty)
    }
}

/// Board 27. See `BoardPictures.swift`. The photo at the pointer is the Mac's
/// own picture of the drag, so the test puts one there.
@MainActor
extension DropTests {
    private nonisolated static let base = """
    filters:
      and:
        - file.inFolder("Findings")
    views:
      - type: table
        name: Findings
        order:
          - file.name
          - severity
          - status
        sort:
          - property: number
            direction: ASC

    """

    @Test(.enabled(if: boardPicturesEnabled)) func board27() async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved
            ContextTheme.themeChanged()
        }
        for (number, size, theme, step) in [(27, 18.0, ColorTheme.navy, "held"), (2701, 22, .navy, "held"), (2702, 18, .paper, "held"), (2703, 18, .navy, "waiting"), (2704, 18, .navy, "added"), (2705, 18, .navy, "spot"), (2706, 18, .navy, "reading"), (2708, 18, .forest, "failed"), (2709, 18, .mocha, "held")] {
            ContextSettings.shared.fontSize = CGFloat(size)
            ContextSettings.shared.colorTheme = theme
            ContextTheme.themeChanged()
            let d = try await DropDesk("# Larkspur findings\n\n![[Findings.base]]\n", size: boardWindowSize) {
                try $0.search.write("Findings/Findings.base", Self.base)
                try FileManager.default.removeItem(at: $0.search.desk.vault.root.appendingPathComponent("Findings/Verbose error on login.md"))
            }
            defer { d.close() }
            let window = d.controller.window
            window.appearance = NSAppearance(named: theme == .paper ? .aqua : .darkAqua)
            defer { window.appearance = nil }
            if step == "failed" { d.transport.reply = { _, _ in "no list" } }
            if step != "held", step != "added", step != "spot" { d.transport.delay = { _ in step == "reading" ? 60_000 : 200 } }
            let (_, target) = try await d.ready(), drag = FakeDrag(file: d.photo)
            defer { drag.end() }
            // The pointer is at the photo, far from the top edge.
            d.controller.chrome.pointer(nil, height: boardWindowSize.height)
            _ = target.draggingEntered(drag)
            if step == "waiting" || step == "failed" { _ = target.performDragOperation(drag) }
            #expect(await d.until { step == "reading" ? d.ext.work?.stage == .reading && d.transport.bodies.count == 1 : d.ext.work?.stage == (step == "failed" ? .failed(RowSortError.noRows.message) : .ready) })
            await d.table.settle()
            let photo = NSImageView(frame: NSRect(x: 0, y: 0, width: 230, height: 170))
            photo.image = NSImage(data: try DropSample.photo(
                DropSample.lines.enumerated().map { ($0.element.0, PhotoSpot(x: 50, y: 60 + 100 * $0.offset, width: 600, height: 60)) }, size: NSSize(width: 720, height: 532), text: 42))
            photo.imageScaling = .scaleProportionallyUpOrDown
            photo.wantsLayer = true
            photo.frameCenterRotation = 5
            if step == "added" || step == "spot" { _ = target.performDragOperation(drag) } else if step != "waiting", step != "failed", let content = window.contentView {
                photo.setFrameOrigin(NSPoint(x: 470, y: content.isFlipped ? 440 : content.bounds.height - 440 - 170))
                content.addSubview(photo)
            }
            await d.table.settle()
            if step == "spot" {
                let row = try #require(d.ext.targets[0].model.rows.first { $0.name.hasPrefix("Door") })
                let source = try #require(d.ext.targets[0].model.photo(of: row)), url = try #require(await d.ext.targets[0].model.find(source, of: row))
                let cut = try await d.ext.environment.cut(url, source.spot)
                // The popover is a window of its own; here it is laid on the page.
                let view = NSHostingView(rootView: PhotoSpotView(cut: cut, name: "walkthrough.png", row: row.name, openNote: {}, openPhoto: {}))
                view.frame = NSRect(x: 600, y: 200, width: view.fittingSize.width, height: view.fittingSize.height)
                window.contentView?.addSubview(view)
                await d.table.settle()
                try boardPicture(window, number)
                view.removeFromSuperview()
                continue
            }
            if theme == .navy { try boardPicture(window, number) } else {
                let folder = try #require(ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"])
                let png = try #require(try windowPicture(window).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("board-\(number).png"))
            }
            photo.removeFromSuperview()
        }
    }

    @Test(.enabled(if: boardPicturesEnabled)) func pictureOfAFix() async throws {
        let (desk, _, fix, _) = try await fixDesk()
        defer { desk.end() }
        let target = try #require(fix.target), drag = FakeDrag(text: Self.message)
        defer { drag.end() }
        #expect(fix.takes(drag, at: target))
        fix.letGo(target)
        try await codeUntil("the fix") { fix.work?.stage == .ready }
        try await Task.sleep(for: .milliseconds(300))
        try boardPicture(desk.window, 2707)
    }
}
