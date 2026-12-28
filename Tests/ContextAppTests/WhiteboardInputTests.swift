import AppKit
import ContextDomain
import ImageIO
import InkCore
import Testing
import UniformTypeIdentifiers
@testable import ContextApp

/// Presses a tool as a click does. Not with `performClick`: its event loop can
/// stop the main run loop, and then the whole test run ends early with no
/// failure to show for it.
@MainActor
func press(_ tool: BoardTool, in container: WhiteboardContainerView) {
    guard let button = container.bar.button(for: tool) else { return }
    button.sendAction(button.action, to: button.target)
}

/// Real events, menus, pictures and VoiceOver on the board's view. The windows
/// are never made key, so these also run on a locked screen.
@MainActor
@Suite(.serialized)
struct WhiteboardInputTests {
    let container: WhiteboardContainerView
    let window: NSWindow
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("whiteboard-input-\(UUID().uuidString)"))
    var view: WhiteboardView { container.boardView }
    var editor: BoardEditor { view.editor }

    init() throws {
        container = WhiteboardContainerView(editor: BoardEditor(file: try BoardEditor.makeEmptyFile()), pasteboard: pasteboard)
        window = NSWindow(contentRect: NSRect(x: 80, y: 90, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        container.layoutSubtreeIfNeeded()
        window.makeFirstResponder(view)
    }

    func key(_ characters: String, _ code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: code))
    }

    /// A mouse event at a place in the view, from its top left. Given to the
    /// view itself: a window that is not on screen does not pass clicks on.
    func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) throws {
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        default: view.mouseUp(with: event)
        }
    }

    func drag(_ x: Double, _ y: Double, _ x2: Double, _ y2: Double) throws {
        try mouse(.leftMouseDown, x, y)
        try mouse(.leftMouseDragged, x2, y2)
        try mouse(.leftMouseUp, x2, y2)
    }

    func box(_ x: Double, _ y: Double, _ x2: Double, _ y2: Double) throws {
        #expect(view.handleKey(try key("r")))
        try drag(x, y, x2, y2)
        #expect(editor.selection.count == 1)
    }

    func bitmap(_ width: Int, _ height: Int, as type: UTType, orientation: Int = 1) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, try #require(ctx.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(target))
        return data as Data
    }

    func waitUntil(_ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(60)
        // Also a number of turns: the main thread may be busy for all that time.
        var turns = 0
        while Date() < end || turns < 500, !condition() {
            turns += 1
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test func theBarStepsAsideWhileDrawing() async throws {
        press(.rectangle, in: container)
        try mouse(.leftMouseDown, 100, 100)
        #expect(await waitUntil { container.bar.alphaValue == 0 })
        try mouse(.leftMouseDragged, 200, 180)
        try mouse(.leftMouseUp, 200, 180)
        #expect(editor.visibleElements.count == 1)
        #expect(editor.tool == .select)
        #expect(await waitUntil { container.bar.alphaValue == 1 })
    }

    // MARK: The Edit menu and keys

    @Test func theEditMenuReachesTheBoard() throws {
        try box(100, 100, 200, 180)
        let menu = EditMenu.make()
        func perform(_ title: String) throws {
            let item = try #require(menu.items.first { $0.title == title })
            let action = try #require(item.action)
            // As a menu does it, but without needing a key window.
            #expect(view.responds(to: action), "\(title)")
            #expect(view.validateMenuItem(item), "\(title)")
            view.perform(action, with: item)
        }
        try perform("Select All")
        try perform("Copy")
        try perform("Paste")
        #expect(editor.visibleElements.count == 2)
        try perform("Undo")
        #expect(editor.visibleElements.count == 1)
        try perform("Redo")
        #expect(editor.visibleElements.count == 2)
        try perform("Select All")
        try perform("Cut")
        #expect(editor.visibleElements.isEmpty)
        #expect(!view.canPerform(#selector(WhiteboardView.copy(_:))))
        try perform("Undo")
        view.selectAll(nil)
        view.delete(nil)
        #expect(editor.visibleElements.isEmpty)
        #expect(!view.canPerform(#selector(WhiteboardView.redo(_:))))
    }

    @Test func commandsTheBoardDoesNotUseGoOn() throws {
        for letter in ["w", "q", "s", "n", "f", ",", "1"] { #expect(try !view.handleKey(key(letter, 0, .command)), "\(letter)") }
        #expect(try !view.handleKey(key("z", 0, [.command, .option])))
        #expect(try !view.handleKey(key("!", 18, [.command, .shift])))
        #expect(try !view.handleKey(key("m")))
    }

    @Test func shiftOneFitsAndSpaceIsHeldQuietly() throws {
        try box(100, 100, 200, 180)
        editor.camera.pan(by: Point2D(x: 9000, y: 0))
        #expect(try view.handleKey(key("!", 18, .shift)))
        let seen = editor.camera.visibleWorldRect(screenSize: editor.viewportSize)
        #expect(seen.contains(try #require(editor.selectionBounds)))
        #expect(try view.handleKey(key(" ", 49)))
        #expect(try view.handleKey(key(" ", 49, repeats: true)))
        #expect(view.spaceIsDown)
        let before = editor.camera.offset
        try drag(100, 100, 160, 100)
        #expect(abs(editor.camera.offset.x - before.x - 60) < 1e-6)
        window.makeFirstResponder(nil)
        #expect(!view.spaceIsDown)
    }

    @Test func tabGoesThroughTheShapesAndOnToTheBar() throws {
        try box(100, 100, 200, 180)
        try box(300, 100, 400, 180)
        let ids = editor.visibleElements.map(\.id)
        try #require(ids.count == 2)
        _ = try view.handleKey(key("", 53))
        for id in ids {
            #expect(try view.handleKey(key("\t", 48)))
            #expect(editor.selection == [id])
            #expect(view.window?.firstResponder === view)
            #expect((view.accessibilityFocusedUIElement as? WhiteboardAXElement)?.shapeID == id)
        }
        #expect(view.nextKeyView === container.bar.toolButtons.first?.button)
        #expect(container.bar.toolButtons.first?.button.previousKeyView === view)
        _ = try view.handleKey(key("\t", 48))
        #expect(editor.selection == [ids[1]])
    }

    // MARK: Typing

    @Test func theTextFieldGrowsFollowsAndUndoes() throws {
        #expect(try view.handleKey(key("t")))
        try mouse(.leftMouseDown, 200, 200)
        try mouse(.leftMouseUp, 200, 200)
        let field = try #require(view.textEditorView)
        #expect(window.firstResponder === field)
        let small = field.frame
        field.insertText("Rather many words in one line", replacementRange: field.selectedRange())
        #expect(field.frame.width > small.width * 3)
        field.insertText("\nand another", replacementRange: field.selectedRange())
        #expect(field.frame.height > small.height * 1.5)
        let before = field.frame.origin
        editor.camera.pan(by: Point2D(x: 40, y: 25))
        var moved = EditOutcome()
        moved.cameraChanged = true
        view.applyOutcome(moved)
        #expect(abs(field.frame.minX - before.x - 40) < 0.01 && abs(field.frame.minY - before.y - 25) < 0.01)
        #expect(field.undoManager?.canUndo == true)
        field.undoManager?.undo()
        #expect(field.string.count < 30)
        #expect(!editor.canUndo)
        view.commitTextField()
        #expect(editor.tool == .select)
        #expect(window.firstResponder === view)
    }

    /// Clicking into another part of the app keeps the words and leaves the
    /// keyboard where it was put.
    @Test func leavingTheFieldKeepsTheWordsAndNotTheKeyboard() throws {
        let elsewhere = NSTextView(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
        container.addSubview(elsewhere)
        view.applyOutcome(editor.beginNewText(at: Point2D(x: 5, y: 5), containerID: nil))
        view.textEditorView?.string = "Kept"
        window.makeFirstResponder(elsewhere)
        #expect(window.firstResponder === elsewhere)
        #expect(editor.visibleElements.count == 1)
        #expect(!view.isEditingText)
    }

    // MARK: The clipboard

    /// Bytes laid out as the browsers' own source does it.
    func packed(_ type: String, _ value: String, for flavour: NSPasteboard.PasteboardType) -> Data {
        var data = Data()
        func number(_ value: Int, _ size: Int = 4) { for byte in 0..<size { data.append(UInt8(truncatingIfNeeded: value >> (8 * byte))) } }
        func bigEndian(_ value: Int) { for byte in 0..<4 { data.append(UInt8(truncatingIfNeeded: value >> (24 - 8 * byte))) } }
        func wide(_ text: String) -> Data { text.data(using: .utf16LittleEndian) ?? Data() }
        let pairs = [("text/odd", "odd"), (type, value)]
        switch flavour {
        case WhiteboardClipboard.chromium:
            number(0)
            number(pairs.count)
            for text in pairs.flatMap({ [$0.0, $0.1] }) {
                number(text.utf16.count)
                data.append(wide(text))
                if text.utf16.count % 2 == 1 { data.append(contentsOf: [0, 0]) }
            }
            let size = data.count - 4
            for byte in 0..<4 { data[byte] = UInt8(truncatingIfNeeded: size >> (8 * byte)) }
        case WhiteboardClipboard.webKit:
            func text(_ text: String) {
                number(text.utf16.count)
                let isNarrow = text.unicodeScalars.allSatisfy { $0.value < 256 }
                data.append(isNarrow ? 1 : 0)
                data.append(isNarrow ? text.data(using: .isoLatin1) ?? Data() : wide(text))
            }
            number(1)
            text("https://example.com")
            number(pairs.count, 8)
            for (type, value) in pairs { text(type); text(value) }
            number(pairs.count, 8)
            for (type, _) in pairs { text(type) }
        default:
            for (type, value) in pairs {
                bigEndian(1)
                for text in [type, value] { bigEndian(wide(text).count); data.append(wide(text)) }
            }
            bigEndian(0)
        }
        return data
    }

    @Test(arguments: ["Lobby", "Zürich", "東京"])
    func shapesArePastedFromEveryBrowsersOwnType(name: String) throws {
        let json = #"{"type":"excalidraw/clipboard","elements":[{"id":"x","type":"rectangle","x":0,"y":0,"width":90,"height":50,"index":"a0"},{"id":"f","type":"frame","name":"\#(name)","x":0,"y":90,"width":90,"height":50,"index":"a1"}],"files":{}}"#
        let type = "application/vnd.excalidraw.clipboard+json"
        let web = NSPasteboard.PasteboardType("org.w3.web-custom-format.type-0")
        var forms: [[NSPasteboard.PasteboardType: Data]] = [WhiteboardClipboard.chromium, WhiteboardClipboard.webKit, WhiteboardClipboard.firefox]
            .map { [$0: packed(type, json, for: $0)] }
        forms.append([WhiteboardClipboard.webFormats: Data(#"{"\#(type)":"\#(web.rawValue)"}"#.utf8), web: Data(json.utf8)])
        for direct in [type, "excalidraw/clipboard", "public.utf8-plain-text"] { forms.append([.init(direct): Data(json.utf8)]) }
        for form in forms {
            pasteboard.clearContents()
            for (type, data) in form { #expect(pasteboard.setData(data, forType: type)) }
            #expect(view.canPerform(#selector(WhiteboardView.paste(_:))))
            let before = editor.visibleElements.count
            view.paste(nil)
            #expect(editor.visibleElements.count == before + 2, "\(form.keys)")
            guard case .frame(let frame)? = editor.visibleElements.last(where: { $0.kind == .frame }) else { Issue.record("no frame"); continue }
            #expect(frame.name == name)
        }
        // Cut short anywhere, it is refused or left alone, and never crashes.
        let whole = editor.visibleElements.count
        for flavour in [WhiteboardClipboard.chromium, WhiteboardClipboard.webKit, WhiteboardClipboard.firefox] {
            let data = packed(type, json, for: flavour)
            for count in stride(from: 0, to: data.count - 60, by: 7) {
                pasteboard.clearContents()
                pasteboard.setData(data.prefix(count), forType: flavour)
                _ = WhiteboardClipboard.candidates(on: pasteboard)
            }
            pasteboard.clearContents()
            pasteboard.setData(Data(repeating: 0xFF, count: 64), forType: flavour)
            view.paste(nil)
        }
        #expect(editor.visibleElements.count == whole)
    }

    // MARK: Pictures

    @Test func aTIFFIsPastedAsAPNG() throws {
        pasteboard.clearContents()
        pasteboard.setData(try bitmap(60, 40, as: .tiff), forType: .tiff)
        view.paste(nil)
        let file = try #require(editor.file.board.files.values.first)
        #expect(file.mimeType == "image/png")
        #expect(file.dataURL.hasPrefix("data:image/png;base64,iVBOR"))
        #expect(editor.visibleElements.first?.width == 60)
    }

    @Test func picturesAreTakenByWhatTheyAre() throws {
        for (type, mime) in [(UTType.png, "image/png"), (.jpeg, "image/jpeg"), (.gif, "image/gif"), (.bmp, "image/png"), (.heic, "image/png")] {
            let picture = try WhiteboardPicture(bitmap(64, 32, as: type))
            #expect(picture.mimeType == mime)
            #expect(picture.width == 64 && picture.height == 32)
        }
        // On its side in the file, upright on the board.
        let turned = try WhiteboardPicture(bitmap(64, 32, as: .tiff, orientation: 6))
        #expect(turned.width == 32 && turned.height == 64)
        #expect(throws: WhiteboardPicture.notAPicture) { try WhiteboardPicture(Data("Only words".utf8)) }
        #expect(throws: WhiteboardPicture.tooManyPixels) { try WhiteboardPicture(hugeAndEmpty()) }
    }

    /// 8,000 by 7,000 pixels of nothing, which is a small file.
    func hugeAndEmpty() throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: 8000, height: 7000, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(target))
        #expect(data.length < BoardEditor.maximumImageBytes)
        return data as Data
    }

    @Test func aDroppedFileThatIsNoPictureIsRefusedInASentence() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "whiteboard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let words = folder.appending(path: "words.txt"), picture = folder.appending(path: "red.png")
        try Data("Only words".utf8).write(to: words)
        try bitmap(20, 20, as: .png).write(to: picture)
        pasteboard.clearContents()
        pasteboard.writeObjects([words as NSURL])
        #expect(!view.drop(pasteboard, at: .zero))
        #expect(editor.file.board.elements.isEmpty)
        #expect(container.statusLabel.stringValue == WhiteboardPicture.notAPicture.sentence)
        #expect(!container.statusLabel.isHidden)
        pasteboard.clearContents()
        pasteboard.writeObjects([picture as NSURL])
        #expect(view.drop(pasteboard, at: .zero))
        #expect(editor.visibleElements.count == 1)
        #expect(container.statusLabel.isHidden)
    }

    @Test func theImageButtonAsksForAPicture() async throws {
        let data = try bitmap(30, 30, as: .png)
        var asked = 0
        view.pictureSource = WhiteboardPictureSource(
            choose: { _ in asked += 1; return URL(fileURLWithPath: "/made/up.png") }, read: { _ in data })
        press(.image, in: container)
        #expect(await waitUntil { editor.visibleElements.count == 1 })
        #expect(editor.selectionBounds?.center == Point2D(x: 400, y: 300))
        #expect(editor.tool == .select)
        #expect(try view.handleKey(key("9")))
        #expect(await waitUntil { editor.visibleElements.count == 2 })
        #expect(asked == 2)
    }

    @Test func anEditDoesNotDecodePicturesAgain() throws {
        view.insertPicture(try bitmap(300, 300, as: .png), at: Point2D(x: 200, y: 200))
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        #expect(view.painter.pictures.decodeCount == 1)
        for _ in 0..<5 {
            view.send(.key(.nudge(x: 1, y: 0)))
            view.cacheDisplay(in: view.bounds, to: rep)
        }
        #expect(view.painter.pictures.decodeCount == 1)
        let red = try #require(rep.colorAt(x: rep.pixelsWide / 4, y: rep.pixelsHigh / 3)?.usingColorSpace(.deviceRGB))
        #expect(red.redComponent > 0.8 && red.greenComponent < 0.5)
    }

    // MARK: Drawing

    func isDark(_ x: Double, _ y: Double, reach: Int = 4) throws -> Bool {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / view.bounds.width
        for dx in -reach...reach {
            for dy in -reach...reach where (rep.colorAt(x: Int(x * scale) + dx, y: Int(y * scale) + dy)?.brightnessComponent ?? 1) < 0.5 { return true }
        }
        return false
    }

    /// Panning moves the last picture and draws only the new edges. That has to
    /// be the same picture as one drawn from the start.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aPannedBoardIsTheSamePicture(look: NSAppearance.Name) throws {
        for index in 0..<40 {
            editor.handle(.key(.tool([.rectangle, .ellipse, .diamond, .arrow, .draw][index % 5])))
            let corner = Point2D(x: Double(index % 8) * 150 - 200, y: Double(index / 8) * 170 - 100)
            for (phase, x, y) in [(EditorPointer.Phase.down, 0.0, 0.0), (.moved, 60, 90), (.up, 120, 40.5)] {
                editor.handle(.pointer(EditorPointer(phase: phase, point: corner + Point2D(x: x, y: y))))
            }
            if index % 3 == 0 { editor.setSelectionBackgroundColor("#ffc9c9") }
            if index % 7 == 0 { editor.rotateSelection(by: 0.4) }
        }
        let id = editor.beginNewText(at: Point2D(x: 300, y: 200), containerID: nil).editingTextID
        editor.commitText(id: id ?? "", text: "Words that are\ncut by the edge")
        editor.insertImage(data: try bitmap(80, 50, as: .png), mimeType: "image/png", naturalWidth: 80, naturalHeight: 50, at: Point2D(x: 780, y: 300))
        view.appearance = NSAppearance(named: look)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        // In a window too, or it would be drawn in other colours.
        let second = NSWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
        second.isReleasedWhenClosed = false
        for (x, y) in [(-7.0, 3.0), (40, 0), (0, -65.5), (-120.25, 90.75), (3000, 0), (-3000, 0), (11, 12)] {
            editor.camera.pan(by: Point2D(x: x, y: y))
            view.cacheDisplay(in: view.bounds, to: rep)
            let fresh = WhiteboardView(editor: editor, pasteboard: pasteboard)
            second.contentView = NSView(frame: container.frame)
            second.contentView?.addSubview(fresh)
            fresh.frame = view.frame
            fresh.appearance = view.appearance
            let other = try #require(fresh.bitmapImageRepForCachingDisplay(in: fresh.bounds))
            fresh.cacheDisplay(in: fresh.bounds, to: other)
            let count = rep.bytesPerRow * rep.pixelsHigh
            let (one, two) = (try #require(rep.bitmapData), try #require(other.bitmapData))
            // Edges of curves are smoothed a little differently when they are
            // moved than when they are drawn there: measured at 7 of 255 on a
            // quiet Mac and 10 on a very busy one, on a few edge values. A
            // strip left behind is whole strokes and fills, off by 50 or more
            // over many values, so it fails this by a wide margin.
            var worst = 0, above = 0
            for index in 0..<count {
                let difference = abs(Int(one[index]) - Int(two[index]))
                worst = max(worst, difference)
                if difference > 8 { above += 1 }
            }
            #expect(worst <= 16 && above <= 64, "after \(x), \(y): worst \(worst), \(above) values over 8")
        }
    }

    /// Light paper: navy stays dark in every appearance.
    private func onPaper() -> () -> Void {
        let saved = ContextSettings.shared.colorTheme
        ContextSettings.shared.colorTheme = .paper
        ContextTheme.themeChanged()
        return { ContextSettings.shared.colorTheme = saved; ContextTheme.themeChanged() }
    }

    @Test func anOpenLineIsNotClosedOnScreen() throws {
        let restore = onPaper()
        defer { restore() }
        let json = #"{"type":"excalidraw","elements":[{"id":"l","type":"line","x":100,"y":100,"width":200,"height":200,"index":"a0","points":[[0,0],[200,0],[200,200]]}]}"#
        try editor.applyRemote(data: Data(json.utf8))
        view.appearance = NSAppearance(named: .aqua)
        #expect(try isDark(200, 100))
        #expect(try isDark(300, 200))
        #expect(try !isDark(200, 200))
    }

    @Test func anArrowFlippedInMidDragIsDrawnWhereItIs() throws {
        let restore = onPaper()
        defer { restore() }
        view.appearance = NSAppearance(named: .aqua)
        #expect(view.handleKey(try key("a")))
        try mouse(.leftMouseDown, 300, 200)
        try mouse(.leftMouseDragged, 400, 300)
        #expect(try isDark(350, 250))
        try mouse(.leftMouseDragged, 400, 100)
        #expect(try isDark(350, 150))
        #expect(try !isDark(350, 250))
        try mouse(.leftMouseUp, 400, 100)
    }

    /// Letters are squeezed when this font is wider, never cut off or left out.
    @Test func theLastLettersOfATextAreOnScreen() throws {
        view.appearance = NSAppearance(named: .aqua)
        let id = try #require(editor.beginNewText(at: Point2D(x: 100, y: 100), containerID: nil).editingTextID)
        editor.commitText(id: id, text: "WWWWWWWWWW")
        editor.setSelection([])
        let width = try #require(editor.element(id: id)).width
        #expect(try isDark(100 + width - 10, 100, reach: 12))
    }

    // MARK: VoiceOver

    @Test func voiceOverFramesMatchTheScreen() throws {
        try box(100, 120, 200, 180)
        let element = try #require(view.accessibilityShapeElements.first)
        let expected = window.convertToScreen(view.convert(NSRect(x: 100, y: 120, width: 100, height: 60), to: nil))
        let frame = element.accessibilityFrame()
        #expect(abs(frame.minX - expected.minX) < 1 && abs(frame.minY - expected.minY) < 1)
        #expect(abs(frame.width - 100) < 1 && abs(frame.height - 60) < 1)
        editor.camera.pan(by: Point2D(x: 30, y: 0))
        #expect(abs(element.accessibilityFrame().minX - expected.minX - 30) < 1)
        editor.setSelection([])
        #expect(element.accessibilityPerformPress())
        #expect(editor.selection == [element.shapeID])
        #expect(view.makeStyleMenu().items.map(\.title) == ["Stroke Colour", "Fill", "Line Width", "", "Bring to Front", "Send to Back", "Group", "Delete"])
    }

    @Test func voiceOverIsOnlyBuiltWhenAskedFor() throws {
        try box(100, 120, 200, 180)
        view.send(.key(.nudge(x: 1, y: 0)))
        #expect(view.accessibilityShapes.isEmpty && view.accessibilityList == nil)
        _ = view.accessibilityChildren()
        #expect(view.accessibilityShapes.count == 1)
    }
}
